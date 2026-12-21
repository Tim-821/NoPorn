#!/usr/bin/env python3
"""
Guard Safe-Install v2 (root 权限安全安装与白名单操作助手)
部署位置：/usr/local/libexec/guard-safe-install.py (root:wheel, chmod 755)
配置位置：/etc/guard-gatekeeper/config.json        (root:wheel, chmod 600)

支持模式（普通账号 a0000 通过 safe-install 免密调用）：
  safe-install --check <安装包>           # 提取信息；若命中白名单则直接免密安装，否则返回 NEED_CHOICE
  safe-install --ai <安装包>              # 提交远端无对话 AI 审核，通过即免密安装
  safe-install --friend <安装包> [备注]    # 推送给朋友手机一键审查，朋友点同意即免密安装
  safe-install --uninstall </Applications/xxx.app>  # 免密卸载普通软件（核心守护组件受保护）
  safe-install --action fix-dns           # 白名单安全操作：重置系统 DNS 为自动获取并刷新缓存
  safe-install --action fix-quarantine </Applications/xxx.app>  # 清除已安装应用的隔离属性
  safe-install <安装包>                   # 终端交互模式（兼容旧用法）
"""

import hashlib
import hmac
import json
import os
import plistlib
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
import uuid
from pathlib import Path

# 强制行缓冲，彻底根除管道传给 GUI 时的缓冲死锁
try:
    sys.stdout.reconfigure(line_buffering=True)
    sys.stderr.reconfigure(line_buffering=True)
except Exception:
    pass

CONFIG_PATH = Path("/etc/guard-gatekeeper/config.json")
NONCE_DB = Path("/var/db/guard-gatekeeper-nonces.log")
STAGING_ROOT = Path("/var/root/.guard-staging")

SUSPICIOUS_NAMES = (
    "mihomo", "clash", "flclash", "sing-box", "singbox", "xray", "v2ray",
    "hysteria", "shadowsocks", "ss-local", "trojan", "wireguard", "openvpn",
    "tor-browser", "torbrowser", "nekoray", "hiddify", "karing", "surge", "stash", "loon", "proxifier"
)
SUSPICIOUS_EXACT_NAMES = {"tor", "tor.real", "arti"}
IGNORE_EXTS = (
    ".strings", ".nib", ".js", ".mjs", ".cjs", ".ts", ".h", ".cc", ".c", ".cpp",
    ".svg", ".png", ".jpg", ".jpeg", ".ico", ".icns", ".json", ".plist", ".css",
    ".html", ".md", ".txt", ".map", ".ttf", ".otf", ".woff", ".woff2", ".lproj"
)

HARD_BLOCK_ENTITLEMENTS = (
    "com.apple.developer.networking.networkextension",
    "com.apple.developer.networking.vpn.api",
    "networkextension",
    "nevpnmanager",
    "nepackettunnelprovider",
)

TRUSTED_TEAM_IDS = {
    "UBF8T346G9",  # Microsoft
    "88L2Q4487U",  # Tencent
    "2ZEFAR8TH3",  # JetBrains
    "JQ525L2MZD",  # Adobe
    "BJ4HAAB9B3",  # Zoom
    "MXGJJ98X76",  # Valve (Steam)
    "5A4RE8SF68",  # Alibaba / DingTalk
    "6N38VWS5BX",  # Kingsoft WPS
}

TRUSTED_BUNDLE_PREFIXES = (
    "com.apple.",
    "com.microsoft.",
    "com.tencent.",
    "com.jetbrains.",
    "com.adobe.",
    "com.kingsoft.",
    "com.alibaba.",
    "com.bytedance.",
    "com.larksuite.",
    "notion.id",
    "md.obsidian",
)

PROTECTED_UNINSTALL_APPS = {
    "FlClash.app",
    "Flight.app",
    "安装助手.app",
    "Santa.app",
    "Safari.app",
    "RustDesk.app",
    "Plucky.app",
    "PluckyHelper.app",
}

LOCAL_PROXY_PORTS = (7890, 7897, 7891, 1087, 8118)


def emit(line: str):
    print(line, flush=True)


def die(msg: str, code: int = 1):
    emit(f"GUARD_ERROR:{msg}")
    print(f"\n❌ [拦截/失败] {msg}", file=sys.stderr, flush=True)
    sys.exit(code)


def run_cmd(cmd, check=False):
    return subprocess.run(cmd, capture_output=True, text=True, check=check)


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def sha256_app_bundle(app_path: Path) -> str:
    h = hashlib.sha256()
    for root, dirs, files in os.walk(app_path):
        dirs.sort()
        files.sort()
        for name in files:
            p = Path(root) / name
            if p.is_symlink():
                h.update(f"SYM:{p.relative_to(app_path)}->{os.readlink(p)}".encode())
            elif p.is_file():
                h.update(f"FILE:{p.relative_to(app_path)}:".encode())
                with p.open("rb") as f:
                    for chunk in iter(lambda: f.read(1024 * 1024), b""):
                        h.update(chunk)
    return h.hexdigest()


def inspect_app(app_path: Path) -> dict:
    info_plist = app_path / "Contents" / "Info.plist"
    bundle_id = ""
    app_name = app_path.stem
    if info_plist.exists():
        try:
            with info_plist.open("rb") as f:
                pl = plistlib.load(f)
            bundle_id = str(pl.get("CFBundleIdentifier", ""))
            app_name = str(pl.get("CFBundleDisplayName") or pl.get("CFBundleName") or app_path.stem)
        except Exception:
            pass

    cs = run_cmd(["codesign", "-dv", "--verbose=4", str(app_path)])
    cs_out = cs.stderr + "\n" + cs.stdout
    team_id = ""
    signers = []
    for line in cs_out.splitlines():
        if line.startswith("TeamIdentifier="):
            team_id = line.split("=", 1)[1].strip()
        elif line.startswith("Authority="):
            signers.append(line.split("=", 1)[1].strip())

    ent_proc = run_cmd(["codesign", "-d", "--entitlements", ":-", str(app_path)])
    entitlements = []
    if ent_proc.returncode == 0 and ent_proc.stdout.strip():
        for line in ent_proc.stdout.splitlines():
            line = line.strip()
            if "<key>" in line and "</key>" in line:
                key = line.replace("<key>", "").replace("</key>", "").strip()
                entitlements.append(key)

    spctl = run_cmd(["spctl", "-a", "-vvv", "-t", "exec", str(app_path)])
    spctl_out = (spctl.stdout + "\n" + spctl.stderr).lower()
    notarized = (spctl.returncode == 0) and ("accepted" in spctl_out)

    suspicious = []
    for root, _, files in os.walk(app_path):
        if "_CodeSignature" in root:
            continue
        for fn in files:
            low = fn.lower()
            if low.endswith(IGNORE_EXTS):
                continue
            if low in SUSPICIOUS_EXACT_NAMES or any(kw in low for kw in SUSPICIOUS_NAMES):
                suspicious.append(fn)

    return {
        "app_name": app_name,
        "bundle_id": bundle_id,
        "team_id": team_id,
        "signer": " / ".join(signers[:2]) if signers else "未签名",
        "notarized": notarized,
        "entitlements": entitlements,
        "suspicious_binaries": sorted(set(suspicious))[:30],
    }


def inspect_pkg(pkg_path: Path) -> dict:
    sig = run_cmd(["pkgutil", "--check-signature", str(pkg_path)])
    out = sig.stdout + "\n" + sig.stderr
    notarized = "signed by a developer certificate issued by apple" in out.lower() and "notarization" in out.lower()
    if "status: signed by a developer certificate issued by apple" in out.lower():
        sp = run_cmd(["spctl", "-a", "-vvv", "-t", "install", str(pkg_path)])
        if sp.returncode == 0:
            notarized = True
    signer = ""
    for line in out.splitlines():
        if "1. Developer ID Installer:" in line or "1. Software Update" in line:
            signer = line.strip()
            break
    return {
        "app_name": pkg_path.stem,
        "bundle_id": f"pkg:{pkg_path.name}",
        "team_id": "",
        "signer": signer or "未知安装包签名",
        "notarized": notarized,
        "entitlements": [],
        "suspicious_binaries": [pkg_path.name] if any(k in pkg_path.name.lower() for k in SUSPICIOUS_NAMES) else [],
    }


def is_local_whitelist_candidate(meta: dict) -> bool:
    if not meta.get("notarized"):
        return False
    # 官方苹果公证版 Tailscale Inc. (W5364U7YZB) 特例直通
    if meta.get("team_id") == "W5364U7YZB" and meta.get("bundle_id", "").startswith("io.tailscale."):
        return True
    ent_text = " ".join(meta.get("entitlements", [])).lower()
    if any(b in ent_text for b in HARD_BLOCK_ENTITLEMENTS):
        return False
    if meta.get("suspicious_binaries"):
        return False
    scan_blob = f"{meta.get('filename', '')} {meta.get('app_name', '')} {meta.get('bundle_id', '')}".lower()
    if any(k in scan_blob for k in SUSPICIOUS_NAMES):
        return False
    if meta.get("team_id") in TRUSTED_TEAM_IDS:
        return True
    bid = meta.get("bundle_id", "").lower()
    return any(bid.startswith(p) for p in TRUSTED_BUNDLE_PREFIXES)


def detect_local_proxies() -> list[str]:
    found = []
    for port in LOCAL_PROXY_PORTS:
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=0.25):
                found.append(f"http://127.0.0.1:{port}")
        except OSError:
            pass
    return found


def api_request(cfg: dict, path: str, method: str = "GET", payload: dict = None, fatal: bool = True) -> dict:
    url = cfg["worker_url"].rstrip("/") + path
    data = json.dumps(payload).encode("utf-8") if payload is not None else None
    headers = {
        "Authorization": f"Bearer {cfg['client_auth_token']}",
        "Content-Type": "application/json",
        "User-Agent": "GuardSafeInstall/2.0 (macOS)",
    }

    # 如果检测到本机 7890/7897 代理正在监听，优先走代理，再回退直连（解决 sudo env_reset 清空代理变量 & 国内直连 workers.dev 超时）
    proxies = detect_local_proxies()
    candidates = proxies + [None] if proxies else [None]

    last_err = None
    for proxy_url in candidates:
        req = urllib.request.Request(url, data=data, headers=headers, method=method)
        try:
            if proxy_url:
                opener = urllib.request.build_opener(
                    urllib.request.ProxyHandler({"http": proxy_url, "https": proxy_url})
                )
            else:
                opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
            timeout = 25 if proxy_url else 12
            with opener.open(req, timeout=timeout) as resp:
                return json.loads(resp.read().decode("utf-8"))
        except urllib.error.HTTPError as e:
            body = e.read().decode("utf-8", errors="ignore")
            die(f"远端审核服务返回错误 HTTP {e.code}: {body}")
        except Exception as e:
            last_err = e
            continue

    if not fatal:
        return {"status": "pending"}
    die(f"无法连接远端审核服务（请确认 FlClash 代理已开启，或检查网络）: {last_err}")


def verify_ticket(ticket: dict, expected_sha256: str, expected_bundle: str, secret: str):
    if not isinstance(ticket, dict):
        die("无效的授权票据格式")
    t_sha = ticket.get("sha256", "")
    t_bundle = ticket.get("bundle_id", "")
    t_issuer = ticket.get("issuer", "")
    t_exp = int(ticket.get("exp", 0))
    t_nonce = ticket.get("nonce", "")
    t_sig = ticket.get("sig", "")

    if t_sha != expected_sha256:
        die("安全警报：票据文件哈希不匹配！")
    if t_bundle != expected_bundle:
        die("安全警报：票据 Bundle ID 不匹配！")
    if time.time() > t_exp:
        die("授权票据已过期（超过 5 分钟），请重新申请。")

    payload = f"{t_sha}|{t_bundle}|{t_issuer}|{t_exp}|{t_nonce}".encode("utf-8")
    expected_sig = hmac.new(secret.encode("utf-8"), payload, hashlib.sha256).hexdigest()
    if not hmac.compare_digest(expected_sig, t_sig):
        die("安全警报：票据 HMAC 签名伪造或无效！")

    used = set()
    if NONCE_DB.exists():
        used = set(NONCE_DB.read_text().splitlines())
    if t_nonce in used:
        die("安全警报：该一次性票据已被使用过，拒绝重放！")
    with NONCE_DB.open("a") as f:
        f.write(f"{t_nonce}\n")
    os.chmod(NONCE_DB, 0o600)


def stage_and_inspect(src: Path):
    if not src.exists():
        die(f"找不到文件：{src}")
    suffix = src.suffix.lower()
    if suffix not in (".dmg", ".app", ".pkg"):
        die("仅支持安装 .dmg / .app / .pkg 格式软件。")

    STAGING_ROOT.mkdir(parents=True, exist_ok=True)
    os.chmod(STAGING_ROOT, 0o700)
    work_dir = STAGING_ROOT / uuid.uuid4().hex
    work_dir.mkdir(mode=0o700)

    mount_point = None
    try:
        emit(f"GUARD_STATUS:正在安全隔离并读取 {src.name} 签名信息…")
        staged_target = work_dir / src.name
        if src.is_dir():
            shutil.copytree(src, staged_target, symlinks=True)
        else:
            shutil.copy2(src, staged_target)

        if suffix == ".dmg":
            mount_point = Path(tempfile.mkdtemp(prefix="guard_dmg_", dir=str(work_dir)))
            res = run_cmd([
                "hdiutil", "attach", str(staged_target),
                "-nobrowse", "-readonly", "-mountpoint", str(mount_point)
            ])
            if res.returncode != 0:
                die(f"挂载 DMG 失败：{res.stderr.strip()}")
            apps = list(mount_point.glob("*.app"))
            pkgs = list(mount_point.glob("*.pkg"))
            if apps:
                copied_app = work_dir / apps[0].name
                shutil.copytree(apps[0], copied_app, symlinks=True)
                install_kind = "app"
                install_obj = copied_app
            elif pkgs:
                copied_pkg = work_dir / pkgs[0].name
                shutil.copy2(pkgs[0], copied_pkg)
                install_kind = "pkg"
                install_obj = copied_pkg
            else:
                die("DMG 中未发现 .app 或 .pkg 文件。")
            run_cmd(["hdiutil", "detach", str(mount_point), "-force"])
            mount_point = None
        elif suffix == ".app":
            install_kind = "app"
            install_obj = staged_target
        else:
            install_kind = "pkg"
            install_obj = staged_target

        if install_kind == "app":
            meta = inspect_app(install_obj)
            file_hash = sha256_app_bundle(install_obj)
        else:
            meta = inspect_pkg(install_obj)
            file_hash = sha256_file(install_obj)

        meta["sha256"] = file_hash
        meta["filename"] = src.name
        emit("GUARD_META:" + json.dumps(meta, ensure_ascii=False))
        return work_dir, install_kind, install_obj, meta, file_hash
    except BaseException:
        if mount_point and mount_point.exists():
            run_cmd(["hdiutil", "detach", str(mount_point), "-force"])
        shutil.rmtree(work_dir, ignore_errors=True)
        raise


def do_install(install_kind: str, install_obj: Path):
    emit("GUARD_STATUS:正在以 root 权限安全安装…")
    if install_kind == "app":
        dest = Path("/Applications") / install_obj.name
        if dest.exists():
            shutil.rmtree(dest)
        shutil.copytree(install_obj, dest, symlinks=True)
        run_cmd(["chown", "-R", "root:wheel", str(dest)])
        run_cmd(["chmod", "-R", "go-w", str(dest)])
        run_cmd(["xattr", "-dr", "com.apple.quarantine", str(dest)])
        return str(dest)
    else:
        res = run_cmd(["installer", "-pkg", str(install_obj), "-target", "/"])
        if res.returncode != 0:
            die(f"PKG 安装失败：{res.stderr.strip()}")
        return install_obj.name


def handle_uninstall(target_arg: str):
    target = Path(target_arg).resolve()
    apps_dir = Path("/Applications").resolve()
    if target.parent != apps_dir or target.suffix != ".app" or not target.exists():
        die("只能卸载 /Applications 目录下的 .app 应用。")
    if target.name in PROTECTED_UNINSTALL_APPS:
        die(f"{target.name} 属于受保护的核心组件，禁止卸载。")
    shutil.rmtree(target)
    emit(f"GUARD_RESULT:UNINSTALLED:{target.name}")
    sys.exit(0)


def handle_action(action: str, extra_arg: str = ""):
    if action == "fix-dns":
        emit("GUARD_STATUS:正在重置网络 DNS 为自动获取并刷新缓存…")
        svcs = run_cmd(["networksetup", "-listallnetworkservices"]).stdout.splitlines()
        for svc in svcs:
            svc = svc.strip()
            if not svc or svc.startswith("An asterisk"):
                continue
            svc = svc.lstrip("*")
            run_cmd(["networksetup", "-setdnsservers", svc, "Empty"])
        run_cmd(["dscacheutil", "-flushcache"])
        run_cmd(["killall", "-HUP", "mDNSResponder"])
        emit("GUARD_RESULT:ACTION_OK:已将全部网络 DNS 重置为自动获取并刷新缓存")
        sys.exit(0)
    elif action == "fix-quarantine":
        if not extra_arg:
            die("请指定 /Applications 下的 .app 路径。")
        target = Path(extra_arg).resolve()
        if target.parent != Path("/Applications").resolve() or target.suffix != ".app" or not target.exists():
            die("只能对 /Applications 下的已安装应用解除隔离属性。")
        run_cmd(["xattr", "-dr", "com.apple.quarantine", str(target)])
        emit(f"GUARD_RESULT:ACTION_OK:已解除 {target.name} 的下载隔离限制")
        sys.exit(0)
    else:
        die(f"不支持的白名单操作：{action}")


def load_cfg() -> dict:
    if not CONFIG_PATH.exists():
        die(f"未找到配置文件 {CONFIG_PATH}，请先由管理员完成初始化。")
    return json.loads(CONFIG_PATH.read_text(encoding="utf-8"))


def main():
    if os.geteuid() != 0:
        die("此脚本必须通过 safe-install (root 权限) 运行。")

    args = sys.argv[1:]
    if not args:
        emit("用法：safe-install [--check|--ai|--friend|--uninstall|--action] <参数>")
        sys.exit(1)

    if args[0] == "--uninstall" and len(args) == 2:
        handle_uninstall(args[1])

    if args[0] == "--action" and len(args) >= 2:
        handle_action(args[1], args[2] if len(args) >= 3 else "")

    mode = "interactive"
    target_path = None
    friend_note = "正常学习/办公软件"

    if args[0] in ("--check", "--ai", "--friend") and len(args) >= 2:
        mode = args[0].lstrip("-")
        target_path = Path(args[1]).resolve()
        if mode == "friend" and len(args) >= 3:
            friend_note = args[2][:100]
    elif len(args) == 1:
        target_path = Path(args[0]).resolve()
    else:
        die("参数格式错误。")

    cfg = load_cfg()
    work_dir, install_kind, install_obj, meta, file_hash = stage_and_inspect(target_path)

    try:
        if mode == "check":
            if is_local_whitelist_candidate(meta):
                emit("GUARD_STATUS:命中大厂白名单，正在签发一次性票据并自动安装…")
                review = api_request(cfg, "/api/review", method="POST", payload=meta)
                if review.get("allow") is True and review.get("ticket"):
                    verify_ticket(review["ticket"], file_hash, meta["bundle_id"], cfg["ticket_hmac_secret"])
                    do_install(install_kind, install_obj)
                    emit(f"GUARD_RESULT:WHITELIST_INSTALLED:{meta['app_name']}")
                    sys.exit(0)
            emit("GUARD_RESULT:NEED_CHOICE:不在大厂直通白名单，请选择「AI 审核」或「朋友审查」")
            sys.exit(0)

        if mode == "ai":
            emit("GUARD_STATUS:正在提交远端无对话 AI 审核…")
            review = api_request(cfg, "/api/review", method="POST", payload=meta)
            if review.get("allow") is True:
                emit(f"GUARD_STATUS:AI 审核通过（{review.get('reason', '通过')}），正在验签安装…")
                verify_ticket(review.get("ticket"), file_hash, meta["bundle_id"], cfg["ticket_hmac_secret"])
                do_install(install_kind, install_obj)
                emit(f"GUARD_RESULT:AI_INSTALLED:{meta['app_name']}")
                sys.exit(0)
            else:
                reason = review.get("reason", "AI 未放行")
                emit(f"GUARD_RESULT:AI_DENIED:{reason}")
                sys.exit(2)

        if mode == "friend":
            emit("GUARD_STATUS:正在推送审查链接到朋友手机…")
            req_resp = api_request(cfg, "/api/request-friend", method="POST", payload={
                **meta,
                "ai_reason": "用户主动发起朋友审查",
                "user_note": friend_note,
            })
            req_id = req_resp["reqId"]
            emit("GUARD_STATUS:已推送到朋友手机，等待朋友点击【同意】…")
            deadline = time.time() + 900
            ticket = None
            while time.time() < deadline:
                time.sleep(2.5)
                st = api_request(cfg, f"/api/status/{req_id}", method="GET", fatal=False)
                status = st.get("status")
                if status == "approved":
                    emit("GUARD_STATUS:朋友已同意，正在验签安装…")
                    ticket = st.get("ticket")
                    break
                elif status == "denied":
                    emit("GUARD_RESULT:FRIEND_DENIED:朋友拒绝了本次安装申请")
                    sys.exit(3)
                elif status == "expired":
                    emit("GUARD_RESULT:FRIEND_DENIED:审查请求已过期")
                    sys.exit(3)
            if not ticket:
                emit("GUARD_RESULT:FRIEND_DENIED:等待朋友审查超时")
                sys.exit(3)
            verify_ticket(ticket, file_hash, meta["bundle_id"], cfg["ticket_hmac_secret"])
            do_install(install_kind, install_obj)
            emit(f"GUARD_RESULT:FRIEND_INSTALLED:{meta['app_name']}")
            sys.exit(0)

        # 终端交互模式（兼容命令行直接运行 safe-install <file>）
        emit(f"   • 软件名：{meta['app_name']} | 签名：{meta['signer']} | 公证：{'✅' if meta['notarized'] else '⚠️'}")
        emit("🤖 正在提交远端审核…")
        review = api_request(cfg, "/api/review", method="POST", payload=meta)
        ticket = None
        if review.get("allow") is True:
            emit(f"✅ 审核通过：{review.get('reason')}")
            ticket = review.get("ticket")
        else:
            emit(f"🚫 AI 审核未放行：{review.get('reason')}")
            ans = input("👉 是否推送给朋友手机一键审查？[y/N]: ").strip().lower()
            if ans != "y":
                sys.exit(0)
            note = input("📝 给朋友留一句说明（直接回车默认）：").strip()[:100] or "正常学习/办公软件"
            req_resp = api_request(cfg, "/api/request-friend", method="POST", payload={
                **meta,
                "ai_reason": review.get("reason", ""),
                "user_note": note,
            })
            req_id = req_resp["reqId"]
            emit("📨 已推送，等待朋友手机点击同意…")
            deadline = time.time() + 900
            while time.time() < deadline:
                time.sleep(3)
                st = api_request(cfg, f"/api/status/{req_id}", method="GET")
                if st.get("status") == "approved":
                    ticket = st.get("ticket")
                    break
                elif st.get("status") in ("denied", "expired"):
                    die(f"朋友审查结果：{st.get('status')}")
            if not ticket:
                die("等待审批超时。")
        verify_ticket(ticket, file_hash, meta["bundle_id"], cfg["ticket_hmac_secret"])
        dest = do_install(install_kind, install_obj)
        emit(f"🎉 安装成功：{dest}")
    finally:
        shutil.rmtree(work_dir, ignore_errors=True)


if __name__ == "__main__":
    main()
