import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// AI 专属分流设置弹窗（Antigravity / Gemini / ChatGPT / Claude 自动跳转指定节点）
class GuardAiRoutingDialog extends ConsumerStatefulWidget {
  final List<String> availableNodes;

  const GuardAiRoutingDialog({super.key, required this.availableNodes});

  @override
  ConsumerState<GuardAiRoutingDialog> createState() =>
      _GuardAiRoutingDialogState();
}

class _GuardAiRoutingDialogState extends ConsumerState<GuardAiRoutingDialog> {
  bool _saving = false;

  String _displayTarget(String raw) {
    if (raw.isEmpty) return '自动·非港原生最快';
    if (raw == kAiTargetFollowMain) return '跟随当前主节点';
    return raw;
  }

  Future<void> _pickNodeFor(String aiKey, String aiLabel) async {
    final prefs = GuardPrefsStore.current;
    final hasCustomFast = prefs.customFastNodes.length >= 2;
    final options = <({String value, String label})>[
      (value: kAiTargetAuto, label: '🤖 自动·非港原生最快（推荐）'),
      (value: kAiTargetFollowMain, label: '跟随主节点'),
      if (hasCustomFast)
        (
          value: kCustomFastGroupName,
          label: '⚡ 自选最快 (${prefs.customFastNodes.length}节点)',
        ),
      for (final n in widget.availableNodes) (value: n, label: n),
    ];

    final current = prefs.aiTargetFor(aiKey);
    final chosen = await dialogs.showCommonDialog<String>(
      child: AlertDialog(
        title: '$aiLabel 专属节点',
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
        ],
        child: SizedBox(
          width: 340,
          height: 360,
          child: ListView.builder(
            itemCount: options.length,
            itemBuilder: (ctx, i) {
              final opt = options[i];
              final selected = opt.value == current;
              return ListItem(
                title: EmojiText(
                  opt.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: selected ? const SelectionBadge() : null,
                onTap: () => Navigator.of(ctx).pop(opt.value),
              );
            },
          ),
        ),
      ),
    );
    if (chosen == null || !mounted) return;
    setState(() => _saving = true);
    try {
      await GuardPrefsStore.setAiTarget(aiKey, chosen);
      await ref
          .read(profilesActionProvider.notifier)
          .rebuildGuardProfileNow();
      if (mounted) {
        setState(() {});
        dialogs.showBanner(
          '$aiLabel 已自动分流至：${_displayTarget(chosen)}',
          level: BannerLevel.success,
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final prefs = GuardPrefsStore.current;
    return AlertDialog(
      title: 'AI 自动分流（无需手动切节点）',
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('完成'),
        ),
      ],
      child: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '检测到以下 AI 网站或登录请求时，自动跳转到对应节点：',
              style: AppTextStyle.footnote.of(context).copyWith(
                    color: context.colorScheme.onSurface.opacity80,
                  ),
            ),
            const SizedBox(height: 10),
            for (final svc in kAiServices)
              ListItem(
                title: Text(svc.label),
                subtitle: EmojiText(
                  '当前：${_displayTarget(prefs.aiTargetFor(svc.key))}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: const GlyphIcon(AppGlyphs.chevronForward),
                onTap: _saving
                    ? null
                    : () => _pickNodeFor(svc.key, svc.label),
              ),
          ],
        ),
      ),
    );
  }
}

/// 内置 Cold Turkey 风格：只增不减「永久拉黑网站」弹窗（无删除按钮，本地即刻生效）
class GuardBlocklistDialog extends ConsumerStatefulWidget {
  const GuardBlocklistDialog({super.key});

  @override
  ConsumerState<GuardBlocklistDialog> createState() =>
      _GuardBlocklistDialogState();
}

class _GuardBlocklistDialogState extends ConsumerState<GuardBlocklistDialog> {
  bool _saving = false;

  Future<void> _addNewDomain() async {
    final raw = await dialogs.showCommonDialog<String>(
      child: const InputDialog(
        title: '添加永久拉黑网址（只增不减）',
        value: '',
        labelText: '输入网址或域名（如 whos.tv）',
      ),
    );
    if (raw == null || raw.trim().isEmpty || !mounted) return;

    setState(() => _saving = true);
    try {
      final res = await GuardPrefsStore.addBlockedInput(raw);
      if (res.added.isNotEmpty) {
        await ref
            .read(profilesActionProvider.notifier)
            .rebuildGuardProfileNow();
        if (mounted) {
          setState(() {});
          dialogs.showBanner(
            '已永久拉黑并立即生效：${res.added.join(", ")}',
            level: BannerLevel.success,
          );
        }
      } else if (mounted) {
        final tip = res.skipped.isNotEmpty
            ? '未添加：${res.skipped.join(" / ")}'
            : '该域名已在黑名单中';
        dialogs.showBanner(tip, level: BannerLevel.warning);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final domains = GuardPrefsStore.current.blockedDomains;
    return AlertDialog(
      title: '永久封禁网站（只增不减）',
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
        TextButton(
          onPressed: _saving ? null : _addNewDomain,
          child: const Text('+ 添加拉黑网址'),
        ),
      ],
      child: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '发现任何漏网新网站（如 whos.tv）直接添加，0.5 秒本地生效。\n本列表仅支持追加、不支持删除。',
              style: AppTextStyle.footnote.of(context).copyWith(
                    color: context.colorScheme.onSurface.opacity80,
                  ),
            ),
            const SizedBox(height: 10),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 240),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: domains.length,
                itemBuilder: (ctx, i) {
                  return ListItem(
                    leading: const GlyphIcon(AppGlyphs.lock),
                    title: Text(domains[i]),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
