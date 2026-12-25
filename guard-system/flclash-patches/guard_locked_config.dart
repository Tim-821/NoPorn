import 'dart:convert';
import 'dart:io';

import 'package:fl_clash/common/guard_user_prefs.dart';

const String kDefaultAirportUrl =
    'https://YOUR-AIRPORT/SUBSCRIPTION-URL';

const String kGuardRulesHeader = '# guard-rules-version: 8';

final _infoNodeRegex = RegExp(
  r'剩余|流量|到期|重置|官网|套餐|网址|过期|联系|群组|公告|更新|订阅|导航',
  caseSensitive: false,
);
final _cleanTagRegex = RegExp(
  r'原生|纯净|家宽|住宅|isp|静态|native|clean|residential',
  caseSensitive: false,
);

typedef GuardClashFetchResult = ({
  String yaml,
  String? userinfoHeader,
  String? label,
});

Future<GuardClashFetchResult> fetchAndBuildGuardClashResult(
  String airportUrl,
) async {
  await GuardPrefsStore.load();
  final resp = await _httpGetClashResponse(airportUrl.trim());
  return (
    yaml: wrapAirportYamlWithGuardRules(resp.body),
    userinfoHeader: resp.userinfoHeader,
    label: resp.label,
  );
}

Future<String> fetchAndBuildGuardClashYaml(String airportUrl) async {
  final res = await fetchAndBuildGuardClashResult(airportUrl);
  return res.yaml;
}

String? _parseContentDispositionLabel(String? header) {
  if (header == null || header.isEmpty) return null;
  final utf8Match = RegExp(
    r"filename\*\s*=\s*UTF-8''([^;\r\n]+)",
    caseSensitive: false,
  ).firstMatch(header);
  if (utf8Match != null) {
    try {
      final decoded = Uri.decodeComponent(utf8Match.group(1)!.trim());
      if (decoded.isNotEmpty) return decoded;
    } catch (_) {}
  }
  final plainMatch = RegExp(
    r'filename\s*=\s*"?([^";\r\n]+)"?',
    caseSensitive: false,
  ).firstMatch(header);
  if (plainMatch != null) {
    final name = plainMatch.group(1)!.trim();
    if (name.isNotEmpty) return name;
  }
  return null;
}

Future<({String body, String? userinfoHeader, String? label})>
_httpGetClashResponse(String url) async {
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..badCertificateCallback = (_, __, ___) => true;
  try {
    final uri = Uri.parse(url);
    final req = await client.getUrl(uri);
    req.headers.set(HttpHeaders.userAgentHeader, 'clash.meta');
    req.headers.set(HttpHeaders.acceptHeader, '*/*');
    final resp = await req.close().timeout(const Duration(seconds: 20));
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw HttpException('机场订阅返回 HTTP ${resp.statusCode}');
    }
    final userinfo = resp.headers.value('subscription-userinfo');
    final label = _parseContentDispositionLabel(
      resp.headers.value('content-disposition'),
    );
    final body = await resp.transform(utf8.decoder).join();
    return (body: body, userinfoHeader: userinfo, label: label);
  } finally {
    client.close(force: true);
  }
}

/// 从任意 Clash YAML 提取真实节点，并按用户本地 GuardUserPrefs 生成极简高可靠配置：
/// - 界面仅展示 1 个主分组【节点】（摆出全部节点 + 可选【⚡自选最快】+ 【⚡全部最快】）
/// - 4 个常用 AI（Antigravity / Gemini / ChatGPT / Claude）自动跳转各自绑定的节点（默认非港原生最快）
/// - 内置 Cold Turkey 只增不减本地域名黑名单（含 whos.tv）
/// - 稳定国内/海外分流 DNS（国内 5ms 直连，绝不误杀正常网站；海外走 Cloudflare Family 成人过滤）
String wrapAirportYamlWithGuardRules(
  String rawYaml, {
  GuardUserPrefs? prefs,
}) {
  final effectivePrefs = prefs ?? GuardPrefsStore.current;
  final lines = const LineSplitter().convert(rawYaml);
  final proxyBlocks = <({String name, List<String> lines})>[];

  bool inProxies = false;
  List<String>? currentBlock;

  void flushBlock() {
    if (currentBlock == null || currentBlock!.isEmpty) return;
    final joined = currentBlock!.join('\n');
    final name = _extractProxyName(joined);
    if (name != null && name.isNotEmpty && !_infoNodeRegex.hasMatch(name)) {
      proxyBlocks.add((name: name, lines: List<String>.from(currentBlock!)));
    }
    currentBlock = null;
  }

  for (final rawLine in lines) {
    final trimmed = rawLine.trim();
    if (!inProxies) {
      if (trimmed == 'proxies:' || trimmed.startsWith('proxies:')) {
        inProxies = true;
      }
      continue;
    }

    if (rawLine.isNotEmpty &&
        !rawLine.startsWith(' ') &&
        !rawLine.startsWith('\t') &&
        !rawLine.startsWith('#') &&
        !rawLine.startsWith('-')) {
      flushBlock();
      break;
    }

    if (trimmed.isEmpty || trimmed.startsWith('#')) continue;

    if (RegExp(r'^\s*-\s+').hasMatch(rawLine)) {
      flushBlock();
      currentBlock = ['  ${trimmed}'];
    } else if (currentBlock != null) {
      currentBlock!.add('    $trimmed');
    }
  }
  flushBlock();

  if (proxyBlocks.isEmpty) {
    throw const FormatException('未能从订阅中解析出有效 Clash 节点（请确认链接支持 Clash/Mihomo 格式）');
  }

  final seenNames = <String>{};
  final uniqueBlocks = <({String name, List<String> lines})>[];
  for (final b in proxyBlocks) {
    if (seenNames.add(b.name)) {
      uniqueBlocks.add(b);
    }
  }

  final allNames = [for (final b in uniqueBlocks) b.name];
  final allNameSet = allNames.toSet();

  final hkAll = allNames.where((n) => _match(n, r'香港|🇭🇰|\bHK\b|Hong')).toList();
  final usAll = allNames.where((n) => _match(n, r'美国|🇺🇸|\bUS\b|United')).toList();
  final jpAll = allNames.where((n) => _match(n, r'日本|🇯🇵|\bJP\b|Japan')).toList();
  final twAll = allNames.where((n) => _match(n, r'台湾|🇹🇼|\bTW\b|Taiwan')).toList();
  final nonHkAll = allNames.where((n) => !hkAll.contains(n)).toList();
  final cleanAll = allNames.where((n) => _cleanTagRegex.hasMatch(n)).toList();
  // AI 默认池严格优先美/日/台原生节点，绝不混入香港、土耳其、越南等易风控/高延迟地区
  final primeAiClean = [
    ...cleanAll.where((n) => usAll.contains(n)),
    ...cleanAll.where((n) => jpAll.contains(n)),
    ...cleanAll.where((n) => twAll.contains(n)),
  ];
  final nonHkClean = cleanAll.where((n) => !hkAll.contains(n)).toList();
  final aiDefaultPool = primeAiClean.isNotEmpty
      ? primeAiClean
      : (nonHkClean.isNotEmpty
          ? nonHkClean
          : (nonHkAll.isNotEmpty ? nonHkAll : allNames));

  // 用户在节点页多选出来的自选最快组合（仅保留当前订阅中存在的有效节点）
  final validCustomFast = effectivePrefs.customFastNodes
      .where((n) => allNameSet.contains(n))
      .toList();
  final hasCustomFast = validCustomFast.length >= 2;

  String resolveAiTarget(String aiKey) {
    final chosen = effectivePrefs.aiTargetFor(aiKey);
    if (chosen == kAiTargetFollowMain) return kMainGroupName;
    if (chosen == kCustomFastGroupName && hasCustomFast) {
      return kCustomFastGroupName;
    }
    if (chosen == kAllFastGroupName) return kAllFastGroupName;
    if (chosen.isNotEmpty && allNameSet.contains(chosen)) return chosen;
    return kAiAutoGroupName;
  }

  final targetAntigravity = resolveAiTarget('antigravity');
  final targetGemini = resolveAiTarget('gemini');
  final targetChatgpt = resolveAiTarget('chatgpt');
  final targetClaude = resolveAiTarget('claude');

  final mainChoices = <String>[
    if (hasCustomFast) kCustomFastGroupName,
    kAllFastGroupName,
    ...allNames,
  ];

  final buf = StringBuffer();
  buf.writeln('''
$kGuardRulesHeader
mixed-port: 7890
allow-lan: false
mode: rule
log-level: warning
ipv6: false

dns:
  enable: true
  listen: 0.0.0.0:1053
  ipv6: false
  enhanced-mode: fake-ip
  fake-ip-range: 198.18.0.1/16
  use-hosts: true
  respect-rules: false
  default-nameserver:
    - 223.5.5.5
    - 119.29.29.29
    - 114.114.114.114
  proxy-server-nameserver:
    - 223.5.5.5
    - 119.29.29.29
    - 114.114.114.114
  direct-nameserver:
    - 223.5.5.5
    - 119.29.29.29
  # 国内 5ms 直连国内 DNS，海外通过 #节点 走代理查询纯 IP Cloudflare Family (1.1.1.3/1.0.0.3)（防国内运营商封1.1.1.3、零循环依赖、实时自动更新过滤成人站）
  fallback-lazy-query: true
  nameserver:
    - 223.5.5.5
    - 119.29.29.29
    - 114.114.114.114
  fallback:
    - "https://1.1.1.3/dns-query#节点"
    - "tls://1.1.1.3#节点"
    - "tls://1.0.0.3#节点"
  fallback-filter:
    geoip: true
    geoip-code: CN
    ipcidr:
      - 240.0.0.0/4
      - 0.0.0.0/32
      - 127.0.0.1/32
  fake-ip-filter:
    - "*.lan"
    - "*.local"
    - "*.arpa"
    - "bilipc.bilibili.com"
    - "geosite:cn"
    - "geosite:private"

proxies:''');

  for (final b in uniqueBlocks) {
    for (final line in b.lines) {
      buf.writeln(line);
    }
  }

  buf.writeln('\nproxy-groups:');
  _writeSelectGroup(buf, kMainGroupName, mainChoices);
  if (hasCustomFast) {
    _writeUrlTestGroup(buf, kCustomFastGroupName, validCustomFast);
  }
  _writeUrlTestGroup(buf, kAllFastGroupName, allNames);
  _writeUrlTestGroup(buf, kAiAutoGroupName, aiDefaultPool);

  buf.writeln('\nrules:');
  buf.writeln('  # [优先级 0] 个人白名单（永不误封）');
  buf.writeln('  - DOMAIN-KEYWORD,muse,$kMainGroupName');
  buf.writeln('  # [优先级 1] PikPak 与内置 Cold-Turkey 只增不减自定义黑名单');
  buf.writeln('  - DOMAIN-KEYWORD,pikpak,REJECT');
  buf.writeln('  - DOMAIN-SUFFIX,mypikpak.com,REJECT');
  buf.writeln('  - DOMAIN-SUFFIX,mypikpak.net,REJECT');
  buf.writeln('  - DOMAIN-SUFFIX,pikpak.me,REJECT');
  buf.writeln('  - DOMAIN-SUFFIX,pikpakapp.com,REJECT');
  buf.writeln('  - DOMAIN-SUFFIX,pikpakdrive.com,REJECT');
  for (final dom in effectivePrefs.blockedDomains) {
    buf.writeln('  - DOMAIN-SUFFIX,$dom,REJECT');
  }
  buf.writeln('''
  # [优先级 2] 实测零误杀核心成人关键词 + 官方精准色情库（与 Clash Verge 方案同源，不靠易死锁的海外 DoH）
  - DOMAIN-KEYWORD,missav,REJECT
  - DOMAIN-KEYWORD,supjav,REJECT
  - DOMAIN-KEYWORD,jable,REJECT
  - DOMAIN-KEYWORD,javbus,REJECT
  - DOMAIN-KEYWORD,javdb,REJECT
  - DOMAIN-KEYWORD,av01,REJECT
  - DOMAIN-KEYWORD,91porn,REJECT
  - DOMAIN-KEYWORD,porn,REJECT
  - DOMAIN-KEYWORD,xvideos,REJECT
  - DOMAIN-KEYWORD,xhamster,REJECT
  - DOMAIN-KEYWORD,xnxx,REJECT
  - DOMAIN-KEYWORD,spankbang,REJECT
  - DOMAIN-KEYWORD,eporner,REJECT
  - DOMAIN-KEYWORD,porntrex,REJECT
  - DOMAIN-KEYWORD,youporn,REJECT
  - DOMAIN-KEYWORD,redtube,REJECT
  - DOMAIN-KEYWORD,tube8,REJECT
  - DOMAIN-KEYWORD,beeg,REJECT
  - DOMAIN-KEYWORD,tnaflix,REJECT
  - DOMAIN-KEYWORD,hqporner,REJECT
  - DOMAIN-KEYWORD,chaturbate,REJECT
  - DOMAIN-KEYWORD,stripchat,REJECT
  - DOMAIN-KEYWORD,bongacams,REJECT
  - DOMAIN-KEYWORD,livejasmin,REJECT
  - DOMAIN-KEYWORD,onlyfans,REJECT
  - DOMAIN-KEYWORD,fansly,REJECT
  - DOMAIN-KEYWORD,nhentai,REJECT
  - DOMAIN-KEYWORD,hanime,REJECT
  - DOMAIN-KEYWORD,hentai,REJECT
  - DOMAIN-KEYWORD,hitomi,REJECT
  - DOMAIN-KEYWORD,exhentai,REJECT
  - DOMAIN-KEYWORD,rule34,REJECT
  - DOMAIN-KEYWORD,danbooru,REJECT
  - DOMAIN-KEYWORD,gelbooru,REJECT
  - DOMAIN-KEYWORD,18comic,REJECT
  - DOMAIN-KEYWORD,jmcomic,REJECT
  - DOMAIN-KEYWORD,sankaku,REJECT
  - DOMAIN-KEYWORD,pthc,REJECT
  - IP-CIDR,0.0.0.0/32,REJECT,no-resolve
  - GEOSITE,category-porn,REJECT
  # [自动 AI 分流] 检测到 Antigravity / Gemini / ChatGPT / Claude 自动跳转指定节点
  - DOMAIN-SUFFIX,antigravity.google,$targetAntigravity
  - DOMAIN-SUFFIX,cloudcode-pa.googleapis.com,$targetAntigravity
  - DOMAIN-SUFFIX,daily-cloudcode-pa.googleapis.com,$targetAntigravity
  - DOMAIN-SUFFIX,antigravity-pa.googleapis.com,$targetAntigravity
  - DOMAIN-SUFFIX,gemini.google.com,$targetGemini
  - DOMAIN-SUFFIX,aistudio.google.com,$targetGemini
  - DOMAIN-SUFFIX,ai.google.dev,$targetGemini
  - DOMAIN-SUFFIX,deepmind.google,$targetGemini
  - DOMAIN-SUFFIX,notebooklm.google.com,$targetGemini
  - DOMAIN-SUFFIX,labs.google,$targetGemini
  - DOMAIN-SUFFIX,generativelanguage.googleapis.com,$targetGemini
  - DOMAIN-SUFFIX,googleapis.com,$targetGemini
  - DOMAIN-SUFFIX,google.com,$targetGemini
  - DOMAIN-SUFFIX,gstatic.com,$targetGemini
  - DOMAIN-SUFFIX,googleusercontent.com,$targetGemini
  - DOMAIN-SUFFIX,openai.com,$targetChatgpt
  - DOMAIN-SUFFIX,chatgpt.com,$targetChatgpt
  - DOMAIN-SUFFIX,oaistatic.com,$targetChatgpt
  - DOMAIN-SUFFIX,oaiusercontent.com,$targetChatgpt
  - DOMAIN-SUFFIX,sora.com,$targetChatgpt
  - DOMAIN-SUFFIX,auth0.com,$targetChatgpt
  - DOMAIN-SUFFIX,anthropic.com,$targetClaude
  - DOMAIN-SUFFIX,claude.ai,$targetClaude
  - DOMAIN-SUFFIX,claude.com,$targetClaude
  - DOMAIN-SUFFIX,claudeusercontent.com,$targetClaude
  # 局域网与 Tailscale（回家连 Immich）直连
  - GEOSITE,private,DIRECT
  - GEOIP,private,DIRECT,no-resolve
  - IP-CIDR,100.64.0.0/10,DIRECT,no-resolve
  # 一劳永逸国内分流：已知国内域名秒直连 + 未知国内 CDN/新 App 自动按中国 IP 直连
  - GEOSITE,cn,DIRECT
  - GEOIP,CN,DIRECT
  # 拦截经海外 Cloudflare Family 解析返回 0.0.0.0 的未知/新冒头成人站点
  - IP-CIDR,0.0.0.0/32,REJECT,no-resolve
  # 其余全部海外正常网站走主【节点】
  - MATCH,$kMainGroupName
''');

  return buf.toString();
}

void _writeSelectGroup(StringBuffer buf, String groupName, List<String> items) {
  final safeItems = items.where((i) => i != groupName).toList();
  buf.writeln('  - name: ${_yamlQuote(groupName)}');
  buf.writeln('    type: select');
  buf.writeln('    proxies:');
  for (final item in safeItems.isEmpty ? ['DIRECT'] : safeItems) {
    buf.writeln('      - ${_yamlQuote(item)}');
  }
}

void _writeUrlTestGroup(StringBuffer buf, String groupName, List<String> nodes) {
  buf.writeln('  - name: ${_yamlQuote(groupName)}');
  buf.writeln('    type: url-test');
  buf.writeln('    hidden: true');
  buf.writeln('    lazy: false');
  buf.writeln('    url: https://www.gstatic.com/generate_204');
  buf.writeln('    interval: 300');
  buf.writeln('    timeout: 3000');
  buf.writeln('    tolerance: 50');
  buf.writeln('    proxies:');
  for (final n in nodes) {
    buf.writeln('      - ${_yamlQuote(n)}');
  }
}

bool _match(String text, String pattern) =>
    RegExp(pattern, caseSensitive: false).hasMatch(text);

String? _extractProxyName(String block) {
  final mSingle = RegExp(r"name\s*:\s*'([^']+)'").firstMatch(block);
  if (mSingle != null) return mSingle.group(1)?.trim();
  final mDouble = RegExp(r'name\s*:\s*"([^"]+)"').firstMatch(block);
  if (mDouble != null) return mDouble.group(1)?.trim();
  final mBare = RegExp(r'name\s*:\s*([^,\}\r\n]+)').firstMatch(block);
  if (mBare != null) return mBare.group(1)?.trim();
  return null;
}

String _yamlQuote(String s) {
  final escaped = s.replaceAll('\\', '\\\\').replaceAll('"', '\\"');
  return '"$escaped"';
}
