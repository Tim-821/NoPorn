import 'dart:convert';
import 'dart:io';

const String kDefaultAirportUrl =
    'https://YOUR-AIRPORT/SUBSCRIPTION-URL';

const String kGuardRulesHeader = '# guard-rules-version: 3';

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

/// 直连拉取任意机场订阅（强制带 User-Agent: clash.meta），提取真实节点并自动按
/// 【速度模式（一键最快 + 按国家）】与【纯净模式（固定选死不跳IP + 按国家）】分类，
/// 同时透传机场响应头中的 subscription-userinfo（已用/总流量/到期日）和订阅名称！
Future<GuardClashFetchResult> fetchAndBuildGuardClashResult(
  String airportUrl,
) async {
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

/// 从任意 Clash YAML 中提取 proxies 块并保留原始节点定义（零字段丢失），
/// 同时提取每个节点的 name 做自动地区/纯净分类。
String wrapAirportYamlWithGuardRules(String rawYaml) {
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

  final hkAll = allNames.where((n) => _match(n, r'香港|🇭🇰|\bHK\b|Hong')).toList();
  final jpAll = allNames.where((n) => _match(n, r'日本|🇯🇵|\bJP\b|Japan|东京|大阪')).toList();
  final sgAll = allNames.where((n) => _match(n, r'新加坡|狮城|🇸🇬|\bSG\b|Singapore')).toList();
  final twAll = allNames.where((n) => _match(n, r'台湾|🇹🇼|\bTW\b|Taiwan|台北')).toList();
  final usAll = allNames.where((n) => _match(n, r'美国|🇺🇸|\bUS\b|United States|洛杉矶|硅谷')).toList();
  final assignedSpeed = {...hkAll, ...jpAll, ...sgAll, ...twAll, ...usAll};
  final otherAll = allNames.where((n) => !assignedSpeed.contains(n)).toList();

  final cleanAll = allNames.where((n) => _cleanTagRegex.hasMatch(n)).toList();
  final usClean = cleanAll.where((n) => _match(n, r'美国|🇺🇸|\bUS\b|United')).toList();
  final jpClean = cleanAll.where((n) => _match(n, r'日本|🇯🇵|\bJP\b|Japan')).toList();
  final hkClean = cleanAll.where((n) => _match(n, r'香港|🇭🇰|\bHK\b|Hong')).toList();
  final twClean = cleanAll.where((n) => _match(n, r'台湾|🇹🇼|\bTW\b|Taiwan')).toList();
  final assignedClean = {...usClean, ...jpClean, ...hkClean, ...twClean};
  final otherClean = cleanAll.where((n) => !assignedClean.contains(n)).toList();

  final orderedSpeedNodes = <String>[
    '⚡ 最快',
    ...hkAll,
    ...jpAll,
    ...sgAll,
    ...twAll,
    ...usAll,
    ...otherAll,
  ];

  // 纯净组：美国/日本/台湾原生 IP 优先（严防 AI/Antigravity 撞香港 IP 报 model unavailable）
  final orderedCleanNodes = <String>[
    ...usClean,
    ...jpClean,
    ...twClean,
    ...otherClean,
    ...hkClean,
  ];
  if (orderedCleanNodes.isEmpty) {
    orderedCleanNodes.addAll([
      ...usAll,
      ...jpAll,
      ...sgAll,
      ...twAll,
      ...otherAll,
      ...hkAll,
    ]);
  }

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
  enhanced-mode: redir-host
  respect-rules: true
  fallback-lazy-query: true
  default-nameserver:
    - 223.5.5.5
    - 119.29.29.29
  # 机场节点服务器域名永远直连国内 DNS（零循环依赖、秒连节点）
  proxy-server-nameserver:
    - 223.5.5.5
    - 119.29.29.29
  # DIRECT 出站（所有国内流量）永远走国内高速 DNS，绝不绕海外一毫秒
  direct-nameserver:
    - 223.5.5.5
    - 119.29.29.29
  # 默认主解析走国内超快 DNS（5ms 返回本省最优 CDN IP），任何国内新 App/新域名天生秒开
  nameserver:
    - 223.5.5.5
    - 119.29.29.29
  # 仅当主解析返回非中国 IP 时，才懒加载触发海外 Cloudflare 成人过滤 DNS（DoH + DoT 双通道）
  fallback:
    - "https://family.cloudflare-dns.com/dns-query#速度"
    - "tls://1.1.1.3#速度"
  fallback-filter:
    geoip: true
    geoip-code: CN
    ipcidr:
      - 240.0.0.0/4
      - 0.0.0.0/32
      - 127.0.0.1/32
  nameserver-policy:
    "geosite:gfw,category-porn":
      - "https://family.cloudflare-dns.com/dns-query#速度"
      - "tls://1.1.1.3#速度"
    "geosite:cn,private":
      - 223.5.5.5
      - 119.29.29.29
  fake-ip-filter:
    - "*.lan"
    - "*.local"
    - "bilipc.bilibili.com"

proxies:''');

  for (final b in uniqueBlocks) {
    for (final line in b.lines) {
      buf.writeln(line);
    }
  }

  buf.writeln('\nproxy-groups:');
  _writeSelectGroup(buf, '速度', orderedSpeedNodes);
  _writeSelectGroup(buf, '纯净', orderedCleanNodes);

  buf.writeln('  - name: "⚡ 最快"');
  buf.writeln('    type: url-test');
  buf.writeln('    hidden: true');
  buf.writeln('    url: https://www.gstatic.com/generate_204');
  buf.writeln('    interval: 300');
  buf.writeln('    tolerance: 50');
  buf.writeln('    proxies:');
  for (final n in allNames) {
    buf.writeln('      - ${_yamlQuote(n)}');
  }

  buf.writeln('''

rules:
  # [最高优先级 0] 个人白名单（绝对永不误封）
  - DOMAIN-KEYWORD,muse,速度
  # [最高优先级 1] 封死漏网色情网盘（PikPak 全系域名）
  - DOMAIN-KEYWORD,pikpak,REJECT
  - DOMAIN-SUFFIX,mypikpak.com,REJECT
  - DOMAIN-SUFFIX,mypikpak.net,REJECT
  - DOMAIN-SUFFIX,pikpak.me,REJECT
  - DOMAIN-SUFFIX,pikpakapp.com,REJECT
  - DOMAIN-SUFFIX,pikpakdrive.com,REJECT
  # [最高优先级 2] 直接连接 0.0.0.0 与官方精准色情库瞬间丢弃
  - IP-CIDR,0.0.0.0/32,REJECT,no-resolve
  - GEOSITE,category-porn,REJECT
  # 显式路由海外成人过滤 DoH/DoT 走代理，封杀第三方未过滤 DoH 绕过
  - DOMAIN,family.cloudflare-dns.com,速度
  - IP-CIDR,1.1.1.3/32,速度,no-resolve
  - IP-CIDR,1.0.0.3/32,速度,no-resolve
  - DOMAIN,dns.google,REJECT
  - DOMAIN,dns.google.com,REJECT
  - DOMAIN,cloudflare-dns.com,REJECT
  - DOMAIN,mozilla.cloudflare-dns.com,REJECT
  - DOMAIN,one.one.one.one,REJECT
  - DOMAIN,dns.quad9.net,REJECT
  - DOMAIN,dns.opendns.com,REJECT
  - DOMAIN-SUFFIX,doh.opendns.com,REJECT
  # AI 服务与 Antigravity / Google 核心域名全部固定走【纯净】美国/日本原生节点（杜绝香港 IP 报 model unavailable）
  - DOMAIN-SUFFIX,anthropic.com,纯净
  - DOMAIN-SUFFIX,claude.ai,纯净
  - DOMAIN-SUFFIX,claude.com,纯净
  - DOMAIN-SUFFIX,openai.com,纯净
  - DOMAIN-SUFFIX,chatgpt.com,纯净
  - DOMAIN-SUFFIX,oaistatic.com,纯净
  - DOMAIN-SUFFIX,oaiusercontent.com,纯净
  - DOMAIN-SUFFIX,gemini.google.com,纯净
  - DOMAIN-SUFFIX,generativelanguage.googleapis.com,纯净
  - DOMAIN-SUFFIX,googleapis.com,纯净
  - DOMAIN-SUFFIX,google.com,纯净
  - DOMAIN-SUFFIX,gstatic.com,纯净
  - DOMAIN-SUFFIX,googleusercontent.com,纯净
  - DOMAIN-SUFFIX,antigravity.google,纯净
  - DOMAIN-SUFFIX,perplexity.ai,纯净
  # 局域网与 Tailscale（回家连 Immich）直连
  - GEOSITE,private,DIRECT
  - GEOIP,private,DIRECT,no-resolve
  - IP-CIDR,100.64.0.0/10,DIRECT,no-resolve
  # 一劳永逸国内分流：已知国内域名秒直连 + 所有未收录的国内 CDN/新 App 自动按中国 IP 直连（绝不加 no-resolve！）
  - GEOSITE,cn,DIRECT
  - GEOIP,CN,DIRECT
  # 拦截经海外 Cloudflare Family 解析返回 0.0.0.0 的未知/新冒头成人站点（严防漏给远程节点）
  - IP-CIDR,0.0.0.0/32,REJECT,no-resolve
  # 其余海外正常流量全部走【速度】
  - MATCH,速度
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
