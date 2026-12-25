import 'dart:convert';
import 'dart:io';

import 'package:fl_clash/common/path.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

const String kAiTargetAuto = '';
const String kAiTargetFollowMain = 'FOLLOW_MAIN';
const String kCustomFastGroupName = '⚡自选最快';
const String kAllFastGroupName = '⚡全部最快';
const String kMainGroupName = '节点';
const String kAiAutoGroupName = 'AI默认';

const List<({String key, String label, String subtitle})> kAiServices = [
  (key: 'antigravity', label: 'Antigravity', subtitle: 'antigravity.google'),
  (key: 'gemini', label: 'Gemini / Google', subtitle: 'gemini.google.com · aistudio · google.com'),
  (key: 'chatgpt', label: 'ChatGPT / OpenAI', subtitle: 'chatgpt.com · openai.com · auth0.com'),
  (key: 'claude', label: 'Claude / Anthropic', subtitle: 'claude.ai · anthropic.com'),
];

const List<String> kDefaultBlockedDomains = [
  'whos.tv',
];

const Set<String> kProtectedSafeDomains = {
  'google.com',
  'googleapis.com',
  'gstatic.com',
  'antigravity.google',
  'apple.com',
  'icloud.com',
  'microsoft.com',
  'github.com',
  'bilibili.com',
  'qq.com',
  'weixin.qq.com',
  'baidu.com',
  'alipay.com',
  'quark.cn',
  'taobao.com',
  'jd.com',
  'zhihu.com',
  'douyin.com',
  'cloudflare.com',
  'ntfy.sh',
  'anthropic.com',
  'claude.ai',
  'openai.com',
  'chatgpt.com',
  'edu.cn',
  'gov.cn',
  'org.cn',
  'com.cn',
  'tailscale.com',
};

class GuardUserPrefs {
  final List<String> customFastNodes;
  final Map<String, String> aiTargets;
  final List<String> blockedDomains;

  const GuardUserPrefs({
    this.customFastNodes = const [],
    this.aiTargets = const {},
    this.blockedDomains = kDefaultBlockedDomains,
  });

  String aiTargetFor(String key) => aiTargets[key] ?? kAiTargetAuto;

  GuardUserPrefs copyWith({
    List<String>? customFastNodes,
    Map<String, String>? aiTargets,
    List<String>? blockedDomains,
  }) {
    return GuardUserPrefs(
      customFastNodes: customFastNodes ?? this.customFastNodes,
      aiTargets: aiTargets ?? this.aiTargets,
      blockedDomains: blockedDomains ?? this.blockedDomains,
    );
  }

  Map<String, dynamic> toJson() => {
        'customFastNodes': customFastNodes,
        'aiTargets': aiTargets,
        'blockedDomains': blockedDomains,
      };

  factory GuardUserPrefs.fromJson(Map<String, dynamic> json) {
    final fast = (json['customFastNodes'] as List?)
            ?.map((e) => e.toString())
            .where((e) => e.isNotEmpty)
            .toList() ??
        const <String>[];
    final aiRaw = json['aiTargets'];
    final aiMap = <String, String>{};
    if (aiRaw is Map) {
      for (final entry in aiRaw.entries) {
        aiMap[entry.key.toString()] = entry.value?.toString() ?? '';
      }
    }
    final mergedBlocked = <String>{...kDefaultBlockedDomains};
    final blockedRaw = json['blockedDomains'];
    if (blockedRaw is List) {
      for (final item in blockedRaw) {
        final d = normalizeGuardDomain(item.toString());
        if (d != null) mergedBlocked.add(d);
      }
    }
    final sortedBlocked = mergedBlocked.toList()..sort();
    return GuardUserPrefs(
      customFastNodes: fast,
      aiTargets: aiMap,
      blockedDomains: sortedBlocked,
    );
  }
}

String? normalizeGuardDomain(String raw) {
  var s = raw.trim().toLowerCase();
  if (s.isEmpty) return null;
  if (!s.contains('://')) s = 'https://$s';
  try {
    final uri = Uri.parse(s);
    var host = uri.host.trim().toLowerCase();
    if (host.startsWith('www.')) host = host.substring(4);
    host = host.replaceAll(RegExp(r'\.+$'), '');
    if (!host.contains('.') || host.length < 4 || host.length > 180) return null;
    if (!RegExp(r'^[a-z0-9.-]+$').hasMatch(host)) return null;
    return host;
  } catch (_) {
    return null;
  }
}

bool isProtectedGuardDomain(String domain) {
  if (kProtectedSafeDomains.contains(domain)) return true;
  for (final safe in kProtectedSafeDomains) {
    if (domain.endsWith('.$safe')) return true;
  }
  return false;
}

class GuardPrefsStore {
  static GuardUserPrefs _current = const GuardUserPrefs();
  static bool _loaded = false;

  static GuardUserPrefs get current => _current;

  /// 多选节点测速的 UI 状态（零 codegen，跨卡片与顶部栏即时联动）
  static final ValueNotifier<bool> multiSelectMode = ValueNotifier<bool>(false);
  static final ValueNotifier<Set<String>> selectedNodes =
      ValueNotifier<Set<String>>(<String>{});

  static void enterMultiSelect([String? initialNode]) {
    final next = Set<String>.from(_current.customFastNodes);
    if (initialNode != null && initialNode.isNotEmpty) {
      next.add(initialNode);
    }
    selectedNodes.value = next;
    multiSelectMode.value = true;
  }

  static void toggleMultiSelectNode(String name) {
    final next = Set<String>.from(selectedNodes.value);
    if (!next.remove(name)) {
      next.add(name);
    }
    selectedNodes.value = next;
  }

  static void exitMultiSelect() {
    multiSelectMode.value = false;
    selectedNodes.value = <String>{};
  }

  static Future<File> _prefsFile() async {
    final dir = await appPath.homeDirPath;
    return File(p.join(dir, 'guard_prefs.json'));
  }

  static Future<GuardUserPrefs> load({bool force = false}) async {
    if (_loaded && !force) return _current;
    try {
      final file = await _prefsFile();
      if (await file.exists()) {
        final content = await file.readAsString();
        final decoded = jsonDecode(content);
        if (decoded is Map<String, dynamic>) {
          _current = GuardUserPrefs.fromJson(decoded);
        }
      }
    } catch (_) {}
    _loaded = true;
    return _current;
  }

  static Future<void> _save(GuardUserPrefs next) async {
    _current = next;
    _loaded = true;
    final file = await _prefsFile();
    await file.writeAsString(jsonEncode(next.toJson()), flush: true);
  }

  static Future<void> setCustomFastNodes(List<String> nodes) async {
    await load();
    final cleaned = nodes.where((n) => n.isNotEmpty).toSet().toList();
    await _save(_current.copyWith(customFastNodes: cleaned));
  }

  static Future<void> setAiTarget(String aiKey, String target) async {
    await load();
    final nextMap = Map<String, String>.from(_current.aiTargets)
      ..[aiKey] = target;
    await _save(_current.copyWith(aiTargets: nextMap));
  }

  /// Cold Turkey 风格：只增不减！只能追加拉黑新域名，绝不提供删除接口。
  static Future<({List<String> added, List<String> skipped})> addBlockedInput(
    String rawInput,
  ) async {
    await load();
    final tokens = rawInput
        .split(RegExp(r'[\s,;，；\n\r]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .take(30);
    final merged = Set<String>.from(_current.blockedDomains);
    final added = <String>[];
    final skipped = <String>[];

    for (final token in tokens) {
      final dom = normalizeGuardDomain(token);
      if (dom == null) {
        skipped.add('$token (格式无效)');
        continue;
      }
      if (isProtectedGuardDomain(dom)) {
        skipped.add('$dom (核心安全域名不可拉黑)');
        continue;
      }
      if (merged.add(dom)) {
        added.add(dom);
      }
    }

    if (added.isNotEmpty) {
      final sorted = merged.toList()..sort();
      await _save(_current.copyWith(blockedDomains: sorted));
    }
    return (added: added, skipped: skipped);
  }
}
