import 'package:flutter/material.dart';

import '../app/app_theme.dart';
import '../capture/recognition_inspector.dart';
import '../data/prompt_library.dart';
import '../diag/diag_log.dart';
import 'editor_page.dart';
import 'prompt_runner_page.dart';
import 'settings_page.dart';

/// 首页：提示词库。
class LibraryPage extends StatefulWidget {
  final PromptLibrary library;

  const LibraryPage({super.key, required this.library});

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  final _inspector = RecognitionInspector();

  @override
  void initState() {
    super.initState();
    DiagLog.instance.log('library_open', {'count': widget.library.items.length});
    widget.library.addListener(_refresh);
    _inspector.onChanged = _refresh;
    _inspector.start();
    // 进首页自动开端侧识别，不用点任何按钮。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _inspector.beginRecognition();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) DiagLog.instance.log('library_build_ok');
    });
  }

  @override
  void dispose() {
    widget.library.removeListener(_refresh);
    _inspector.dispose();
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  Future<void> _create() async {
    DiagLog.instance.log('tap_new');
    final result = await Navigator.of(context).push<PromptItem>(
      MaterialPageRoute(
        builder: (_) => EditorPage(library: widget.library),
      ),
    );
    if (result != null && mounted) {
      await widget.library.upsert(result);
    }
  }

  Future<void> _edit(PromptItem item) async {
    final result = await Navigator.of(context).push<PromptItem>(
      MaterialPageRoute(
        builder: (_) => EditorPage(library: widget.library, item: item),
      ),
    );
    if (result != null && mounted) {
      await widget.library.upsert(result);
    }
  }

  Future<void> _start(PromptItem item) async {
    DiagLog.instance.log('tap_card', {'itemId': item.id});
    DiagLog.instance.log('library_tap', {'itemId': item.id});
    DiagLog.instance.log('prompt_tap', {'itemId': item.id});
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            PromptRunnerPage(library: widget.library, item: item),
      ),
    );
    if (mounted) {
      DiagLog.instance
          .log('runner_push_result', {'itemId': item.id, 'pushed': true});
    }
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SettingsPage(library: widget.library),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _showItemMenu(PromptItem item) async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('编辑'),
              onTap: () {
                Navigator.of(context).pop();
                _edit(item);
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline, color: AppColors.danger),
              title: const Text('删除', style: TextStyle(color: AppColors.danger)),
              onTap: () {
                Navigator.of(context).pop();
                _confirmDelete(item);
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmDelete(PromptItem item) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: const Text('删除提示词', style: TextStyle(fontSize: 17)),
        content: Text('「${item.title}」删除后不可恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除', style: TextStyle(color: AppColors.danger)),
          ),
        ],
      ),
    );
    if (ok == true) await widget.library.delete(item.id);
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.library.items;

    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _create,
        backgroundColor: AppColors.accent,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add),
        label: const Text('新建提示词'),
      ),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 12, 8),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      '提词',
                      style: TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: _openSettings,
                    icon: const Icon(Icons.settings_outlined),
                    tooltip: '设置',
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: InspectionCard(
                inspector: _inspector,
                onReset: _inspector.reset,
              ),
            ),
            Expanded(
              child: items.isEmpty
                  ? _EmptyState(
                      onRestore: () => widget.library.restoreSample(),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
                      itemCount: items.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 10),
                      itemBuilder: (context, index) {
                        final item = items[index];
                        return _PromptCard(
                          item: item,
                          onTap: () => _start(item),
                          onMenu: () => _showItemMenu(item),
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

class _PromptCard extends StatelessWidget {
  final PromptItem item;
  final VoidCallback onTap;
  final VoidCallback onMenu;

  const _PromptCard({
    required this.item,
    required this.onTap,
    required this.onMenu,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        onLongPress: onMenu,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: AppColors.accent.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(Icons.record_voice_over_outlined,
                    color: AppColors.accent, size: 22),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      item.preview,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.textTertiary,
                        height: 1.4,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '${item.sentenceCount} 句',
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                onPressed: onMenu,
                icon: const Icon(Icons.more_horiz, size: 20),
                color: AppColors.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 首页顶端「识别实时内容（验证用）」卡片：只观察识别结果，不影响原有流程。
class InspectionCard extends StatelessWidget {
  final RecognitionInspector inspector;
  final VoidCallback onReset;

  const InspectionCard({super.key, required this.inspector, required this.onReset});

  @override
  Widget build(BuildContext context) {
    final reversed = inspector.partialTexts.reversed.toList();
    final errorText = inspector.lastErrorCode ?? '无';
    return GestureDetector(
      onTap: onReset,
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Text(
                  '识别实时内容（验证用）',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: Colors.white),
                ),
                const Spacer(),
                Text(
                  inspector.statusLabel,
                  style: TextStyle(
                    fontSize: 12,
                    color: inspector.status == InspectionStatus.listening
                        ? AppColors.accent
                        : AppColors.textSecondary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            SizedBox(
              height: 96,
              child: reversed.isEmpty
                  ? const Center(
                      child: Text(
                        '暂未识别到内容',
                        style: TextStyle(fontSize: 16, color: AppColors.textTertiary),
                      ),
                    )
                  : ListView.builder(
                      reverse: true,
                      itemCount: reversed.length,
                      itemBuilder: (context, index) => Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Text(
                          reversed[index],
                          style: const TextStyle(fontSize: 19, color: Colors.white),
                        ),
                      ),
                    ),
            ),
            const SizedBox(height: 8),
            Text(
              '${inspector.statusLabel} · 音频块 ${inspector.taps} · 结果 ${inspector.partialCount} 次 · 错误码：$errorText',
              style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  final VoidCallback onRestore;

  const _EmptyState({required this.onRestore});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.article_outlined, size: 48, color: Colors.white24),
            const SizedBox(height: 16),
            const Text(
              '还没有提示词',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            const Text(
              '新建一段稿子，自拍时对着镜头读，文字会跟着你走。',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
            ),
            const SizedBox(height: 20),
            OutlinedButton(
              onPressed: onRestore,
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.accent,
                side: const BorderSide(color: AppColors.accent),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(22),
                ),
              ),
              child: const Text('使用示例提示词'),
            ),
          ],
        ),
      ),
    );
  }
}
