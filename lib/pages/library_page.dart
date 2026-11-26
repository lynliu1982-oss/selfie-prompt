import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app/app_theme.dart';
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
  @override
  void initState() {
    super.initState();
    DiagLog.instance.log('library_open', {'count': widget.library.items.length});
    widget.library.addListener(_refresh);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) DiagLog.instance.log('library_build_ok');
    });
  }

  @override
  void dispose() {
    widget.library.removeListener(_refresh);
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

  String? _tag;

  Future<void> _addTag() async {
    var name = '';
    final tag = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('新建标签'),
        content: TextField(autofocus: true, maxLength: 20,
          onChanged: (value) => name = value.trim()),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(context, name), child: const Text('添加')),
        ],
      ),
    );
    if (mounted && tag != null && tag.isNotEmpty) {
      await widget.library.addTag(tag);
    }
  }

  Future<void> _assignTags(PromptItem item) async {
    if (widget.library.tags.isEmpty) await _addTag();
    if (!mounted || widget.library.tags.isEmpty) return;
    final selected = item.tags.toSet();
    final save = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(builder: (context, refresh) => AlertDialog(
        title: const Text('标签'),
        content: SingleChildScrollView(child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final tag in widget.library.tags)
              CheckboxListTile(title: Text(tag), value: selected.contains(tag),
                onChanged: (value) => refresh(() {
                  if (value == true) { selected.add(tag); } else { selected.remove(tag); }
                })),
          ],
        )),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('保存')),
        ],
      )),
    );
    if (!mounted || save != true) return;
    final current = widget.library.byId(item.id);
    if (current != null) await widget.library.upsert(current.copyWith(tags: selected.toList()));
  }

  Future<void> _openReview() async {
    const id = String.fromEnvironment('APP_STORE_APP_ID');
    if (RegExp(r'^\d+(PromptItem item) async {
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
              leading: const Icon(Icons.label_outline),
              title: const Text('标签'),
              onTap: () {
                Navigator.of(context).pop();
                _assignTags(item);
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
    final items = widget.library.items.where((item) => _tag == null || item.tags.contains(_tag)).toList();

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
            if (widget.library.showReview)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Card(child: ListTile(
                  leading: const Icon(Icons.star_outline),
                  title: const Text('邀请您为我们的项目给出评价'),
                  onTap: _openReview,
                  trailing: IconButton(
                    tooltip: '关闭评价邀请',
                    icon: const Icon(Icons.close),
                    onPressed: widget.library.dismissReview,
                  ),
                )),
              ),
            SizedBox(height: 52, child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: [
                for (final tag in <String?>[null, ...widget.library.tags])
                  Padding(padding: const EdgeInsets.only(right: 8), child: ChoiceChip(
                    label: Text(tag ?? '全部'), selected: _tag == tag,
                    onSelected: (_) => setState(() => _tag = tag),
                  )),
                ActionChip(avatar: const Icon(Icons.add), label: const Text('新建标签'), onPressed: _addTag),
              ],
            )),
            Expanded(
              child: items.isEmpty && _tag != null
                  ? const Center(child: Text('这个标签下还没有提示词'))
                  : items.isEmpty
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
                      ['${item.sentenceCount} 句', ...item.tags].join(' · '),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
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
).hasMatch(id)) {
      const channel = MethodChannel('selfie_prompt/capture');
      try {
        if (await channel.invokeMethod<bool>('openAppStoreReview', id) == true) return;
      } on PlatformException {
        // Show the same availability message if iOS cannot open the page.
      } on MissingPluginException {
        // The review destination is an iOS feature.
      }
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('App Store 评价页暂未开放')),
      );
    }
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
