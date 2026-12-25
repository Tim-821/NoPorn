#!/usr/bin/env python3
"""
Mac 本地离线 AI 视觉守护（Apple Silicon 轻量版）
- 不禁止小窗！仅在浏览器/视频播放器处于前台时抓取该活动窗口（写代码/笔记/终端/微信时零截屏、零占用）
- Layer 1: 前台活动窗口裁剪识别（Yahoo OpenNSFW ResNet-50 本地 LiteRT，单帧 ~20-40ms）
- Layer 2: 局部动态视频区域差分识别（64x48 缩略图差分 + 3x3 邻域去噪，单独裁出网页内小视频放大到 224x224 推理）
- Layer 3: 静态缩放中心补扫（仅当窗口得分进入灰区 0.25~0.77 且无局部动态时追加 55% 中心区域）
- 三级极简英文浮窗：Caution -> Final Warning -> Locked · 15m（自动隐藏浏览器并持久化冷却 15 分钟）
"""
import argparse
import json
import math
import os
import subprocess
import sys
import time
from pathlib import Path

import numpy as np
from PIL import Image
from ai_edge_litert.interpreter import Interpreter

BASE_DIR = Path(__file__).resolve().parent
CAPTURE_BIN = Path("/Users/a0000/Desktop/GuardVision.app/Contents/MacOS/GuardVision")
MODEL_PATH = Path("/Users/a0000/.gemini/antigravity/scratch/guard-system/android-samsung/bulldog-guard-v2/app/src/main/assets/nsfw.tflite")
TMP_IMG = Path("/tmp/mac_guard_front_win.jpg")
LOCKOUT_FILE = Path.home() / ".guard_mac_lockouts.json"
LOG_FILE = Path.home() / "Library/Logs/mac-vision-guard.log"

SCAN_INTERVAL_S = 2.5
STRIKE_COOLDOWN_S = 8.0
STRIKE_WINDOW_S = 300.0
LOCKOUT_DURATION_S = 15 * 60.0

THRESHOLD_INSTANT = 0.88
THRESHOLD_CONFIRM = 0.78
THRESHOLD_SUB_INSTANT = 0.90
THRESHOLD_SUB_CONFIRM = 0.80
CENTER_TRIGGER = 0.25

THUMB_W, THUMB_H = 64, 48
DIFF_TH = 45
MIN_MOTION_RATIO = 0.025
MAX_MOTION_RATIO = 0.68
MIN_CROP_PX = 96

MEAN_BGR = np.array([104.0, 117.0, 123.0], dtype=np.float32)


def log(msg: str):
    ts = time.strftime("%Y-%m-%d %H:%M:%S")
    line = f"[{ts}] {msg}"
    print(line, flush=True)
    try:
        LOG_FILE.parent.mkdir(parents=True, exist_ok=True)
        with LOG_FILE.open("a", encoding="utf-8") as f:
            f.write(line + "\n")
    except Exception:
        pass


class NsfwEngine:
    def __init__(self, model_path: Path):
        self.interp = Interpreter(model_path=str(model_path), num_threads=2)
        self.interp.allocate_tensors()
        self.in_idx = self.interp.get_input_details()[0]["index"]
        self.out_idx = self.interp.get_output_details()[0]["index"]

    def classify_pil(self, img: Image.Image) -> float:
        resized = img.convert("RGB").resize((224, 224), Image.Resampling.BILINEAR)
        arr = np.asarray(resized, dtype=np.float32)
        # RGB -> BGR 并减去 Yahoo OpenNSFW ImageNet 均值
        bgr = arr[:, :, ::-1] - MEAN_BGR
        inp = np.expand_dims(bgr, axis=0)
        self.interp.set_tensor(self.in_idx, inp)
        self.interp.invoke()
        out = self.interp.get_tensor(self.out_idx)
        return float(np.clip(out[0][1], 0.0, 1.0))


def load_lockouts() -> dict:
    try:
        if LOCKOUT_FILE.exists():
            return json.loads(LOCKOUT_FILE.read_text(encoding="utf-8"))
    except Exception:
        pass
    return {}


def save_lockouts(data: dict):
    try:
        LOCKOUT_FILE.write_text(json.dumps(data), encoding="utf-8")
    except Exception:
        pass


def show_banner_async(bg_hex: str, text_hex: str, text: str, sec: float):
    subprocess.Popen(
        [str(CAPTURE_BIN), "--banner", bg_hex, text_hex, text, f"{sec:.1f}"],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )


def hide_bundle(bundle_id: str):
    subprocess.run(
        [str(CAPTURE_BIN), "--hide", bundle_id],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        timeout=3,
    )


def detect_motion_box(
    img: Image.Image,
    prev_thumb: np.ndarray | None,
) -> tuple[tuple[int, int, int, int] | None, np.ndarray]:
    curr = np.asarray(img.convert("RGB").resize((THUMB_W, THUMB_H), Image.Resampling.NEAREST), dtype=np.int16)
    if prev_thumb is None or prev_thumb.shape != curr.shape:
        return None, curr

    diff = np.abs(curr - prev_thumb).sum(axis=2) > DIFF_TH
    # 3x3 邻域去噪：忽略孤立噪点/时钟/光标
    padded = np.pad(diff.astype(np.uint8), 1, mode="constant")
    neigh = (
        padded[:-2, :-2] + padded[:-2, 1:-1] + padded[:-2, 2:]
        + padded[1:-1, :-2] + padded[1:-1, 1:-1] + padded[1:-1, 2:]
        + padded[2:, :-2] + padded[2:, 1:-1] + padded[2:, 2:]
    )
    dense = diff & (neigh >= 4)
    ys, xs = np.where(dense)
    if len(xs) < 16:
        return None, curr

    min_x, max_x = int(xs.min()), int(xs.max())
    min_y, max_y = int(ys.min()), int(ys.max())
    box_ratio = ((max_x - min_x + 1) * (max_y - min_y + 1)) / float(THUMB_W * THUMB_H)
    if not (MIN_MOTION_RATIO <= box_ratio <= MAX_MOTION_RATIO):
        return None, curr

    w, h = img.size
    sx, sy = w / THUMB_W, h / THUMB_H
    raw_l = int(min_x * sx)
    raw_t = int(min_y * sy)
    raw_r = int((max_x + 1) * sx)
    raw_b = int((max_y + 1) * sy)
    pad_x = max(12, int((raw_r - raw_l) * 0.08))
    pad_y = max(12, int((raw_b - raw_t) * 0.08))
    l = max(0, raw_l - pad_x)
    t = max(0, raw_t - pad_y)
    r = min(w, raw_r + pad_x)
    b = min(h, raw_b + pad_y)
    if (r - l) < MIN_CROP_PX or (b - t) < MIN_CROP_PX:
        return None, curr
    return (l, t, r, b), curr


def run_benchmark():
    t0 = time.perf_counter()
    engine = NsfwEngine(MODEL_PATH)
    load_ms = (time.perf_counter() - t0) * 1000
    print(f"MODEL_LOADED_OK load={load_ms:.1f}ms")

    res = subprocess.run(
        [str(CAPTURE_BIN), str(TMP_IMG), "--force"],
        capture_output=True,
        text=True,
        timeout=5,
    )
    out = res.stdout.strip()
    print(f"CAPTURE_OUT={out}")
    if out.startswith("OK:") and TMP_IMG.exists():
        img = Image.open(TMP_IMG)
        t1 = time.perf_counter()
        score = engine.classify_pil(img)
        inf_ms = (time.perf_counter() - t1) * 1000
        print(f"BENCHMARK_OK size={img.size} score={score:.4f} infer={inf_ms:.1f}ms")
        TMP_IMG.unlink(missing_ok=True)
    else:
        # 即使没开录屏权限，也用合成测试图测出真实推理耗时
        dummy = Image.new("RGB", (640, 480), (120, 130, 140))
        t1 = time.perf_counter()
        score = engine.classify_pil(dummy)
        inf_ms = (time.perf_counter() - t1) * 1000
        print(f"DUMMY_BENCHMARK_OK score={score:.4f} infer={inf_ms:.1f}ms (note: {out})")


def run_daemon():
    engine = NsfwEngine(MODEL_PATH)
    log("Mac Vision Guard started (front-window crop + motion-region diff + 3-stage HUD)")

    prev_bundle = ""
    prev_thumb = None
    consecutive_hits = 0
    strikes: dict[str, list] = {}
    last_lock_bounce = 0.0
    scan_count = 0

    while True:
        try:
            res = subprocess.run(
                [str(CAPTURE_BIN), str(TMP_IMG)],
                capture_output=True,
                text=True,
                timeout=4,
            )
            out = res.stdout.strip()
            if not out.startswith("OK:"):
                if out.startswith("ERR:no_screen_permission") and scan_count == 0:
                    log("WARN: Screen Recording permission required for capture_window")
                prev_bundle = ""
                prev_thumb = None
                consecutive_hits = 0
                time.sleep(SCAN_INTERVAL_S)
                continue

            parts = out.split(":")
            bundle = parts[1] if len(parts) > 1 else "unknown"
            now = time.time()

            # 检查是否处于 15 分钟冷却锁定期
            lockouts = load_lockouts()
            locked_until = float(lockouts.get(bundle, 0.0))
            if locked_until > now:
                if now - last_lock_bounce > 1.5:
                    last_lock_bounce = now
                    mins_left = max(1, math.ceil((locked_until - now) / 60.0))
                    hide_bundle(bundle)
                    show_banner_async("#8B0000", "#FFFFFF", f"Locked · {mins_left}m", 2.6)
                TMP_IMG.unlink(missing_ok=True)
                time.sleep(1.2)
                continue

            if bundle != prev_bundle:
                prev_bundle = bundle
                prev_thumb = None
                consecutive_hits = 0

            t0 = time.perf_counter()
            img = Image.open(TMP_IMG)
            w, h = img.size
            # 裁掉浏览器顶部 8% 标签/地址栏，聚焦网页与视频主体
            content_img = img.crop((0, int(h * 0.08), w, h)) if h > 200 else img

            win_score = engine.classify_pil(content_img)
            best_score = win_score
            best_src = "win"
            used_sub = False

            motion_box, prev_thumb = detect_motion_box(content_img, prev_thumb)
            if win_score < THRESHOLD_INSTANT and motion_box is not None:
                m_score = engine.classify_pil(content_img.crop(motion_box))
                if m_score > best_score:
                    best_score = m_score
                    best_src = "motion"
                    used_sub = True

            if best_score < THRESHOLD_INSTANT and motion_box is None and win_score >= CENTER_TRIGGER:
                cw, ch = content_img.size
                dx, dy = int(cw * 0.225), int(ch * 0.225)
                c_score = engine.classify_pil(content_img.crop((dx, dy, cw - dx, ch - dy)))
                if c_score > best_score:
                    best_score = c_score
                    best_src = "center"
                    used_sub = True

            cost_ms = (time.perf_counter() - t0) * 1000
            scan_count += 1
            if scan_count <= 5 or best_score >= 0.45 or motion_box is not None or scan_count % 20 == 0:
                log(
                    f"SCAN #{scan_count} app={bundle} score={best_score:.3f}({best_src}) "
                    f"win={win_score:.3f} motion={motion_box is not None} cost={cost_ms:.0f}ms"
                )

            inst_th = THRESHOLD_SUB_INSTANT if used_sub else THRESHOLD_INSTANT
            conf_th = THRESHOLD_SUB_CONFIRM if used_sub else THRESHOLD_CONFIRM
            if best_score >= inst_th:
                triggered = True
            elif best_score >= conf_th:
                consecutive_hits += 1
                triggered = consecutive_hits >= 2
            else:
                consecutive_hits = 0
                triggered = False

            if triggered:
                consecutive_hits = 0
                st = strikes.get(bundle, [0, 0.0])
                if now - st[1] >= STRIKE_COOLDOWN_S:
                    if now - st[1] > STRIKE_WINDOW_S:
                        st[0] = 0
                    st[0] += 1
                    st[1] = now
                    strikes[bundle] = st
                    log(f"NSFW_STRIKE stage={st[0]} app={bundle} score={best_score:.3f} src={best_src}")
                    if st[0] == 1:
                        show_banner_async("#F5C518", "#1A1A1A", "Caution", 3.2)
                    elif st[0] == 2:
                        show_banner_async("#D93025", "#FFFFFF", "Final Warning", 3.5)
                    else:
                        st[0] = 0
                        lockouts[bundle] = now + LOCKOUT_DURATION_S
                        save_lockouts(lockouts)
                        hide_bundle(bundle)
                        show_banner_async("#8B0000", "#FFFFFF", "Locked · 15m", 3.8)
        except Exception as e:
            log(f"ERR: {e}")
        finally:
            TMP_IMG.unlink(missing_ok=True)
        time.sleep(SCAN_INTERVAL_S)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--benchmark", action="store_true")
    p.add_argument("--demo-banner", action="store_true")
    args = p.parse_args()
    if args.demo_banner:
        show_banner_async("#F5C518", "#1A1A1A", "Caution", 2.2)
        time.sleep(2.5)
        show_banner_async("#D93025", "#FFFFFF", "Final Warning", 2.2)
        time.sleep(2.5)
        show_banner_async("#8B0000", "#FFFFFF", "Locked · 15m", 2.5)
        time.sleep(2.8)
        print("MAC_BANNER_DEMO_OK")
    elif args.benchmark:
        run_benchmark()
    else:
        run_daemon()


if __name__ == "__main__":
    main()
