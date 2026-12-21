import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../app/app_theme.dart';
import '../capture/native_capture.dart';
import '../capture/record_format.dart';
import '../data/prompt_library.dart';
import '../data/saved_recordings.dart';
import '../i18n/app_strings.dart';

/// 按语言格式化保存时间：中 / 日用「M月d日 H:mm」，韩用「M월 d일」，
/// 其余用「M/d H:mm」。
String _formatSavedTime(int createdAtMs, String lang) {
  final dt = DateTime.fromMillisecondsSinceEpoch(createdAtMs);
  final minute = dt.minute.toString().padLeft(2, '0');
  final hm = '${dt.hour}:$minute';
  if (lang == 'zh' || lang == 'ja') {
    return '${dt.month}月${dt.day}日 $hm';
  }
  if (lang == 'ko') {
    return '${dt.month}월 ${dt.day}일 $hm';
  }
  return '${dt.month}/${dt.day} $hm';
}

/// 标题行文案见 _titleText。
/// 标题行：自己改过的标题优先，没有就显示提示词标题，再没有显示“未命名”。
String _titleText(SavedItem item, String lang) {
  final title = item.title?.trim();
  if (title != null && title.isNotEmpty) return title;
  final promptTitle = item.promptTitle?.trim();
  if (promptTitle != null && promptTitle.isNotEmpty) return promptTitle;
  return AppStrings.text(lang, 'untitled');
}

/// 首页“已保存”标签：两个文件夹——已保存的视频 / 已保存的音频。
class SavedPage extends StatefulWidget {
  final PromptLibrary library;

  const SavedPage({super.key, required this.library});

  @override
  State<SavedPage> createState() => _SavedPageState();
}

class _SavedPageState extends State<SavedPage> {
  List<SavedItem> _items = [];
  bool _loaded = false;

  /// 当前界面文案语言（跟随 App 语言设置）。
  String get _lang => AppStrings.resolve(widget.library.settings.language);

  String _t(String key, [Map<String, String>? params]) =>
      AppStrings.text(_lang, key, params);

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final items = await SavedRecordings.instance.load();
    if (!mounted) return;
    setState(() {
      _items = items;
      _loaded = true;
    });
  }

  Future<void> _openFolder(String kind) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SavedFolderPage(kind: kind, library: widget.library),
      ),
    );
    // 从文件夹回来后刷新数量（里面可能删过）。
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final videos = _items.where((e) => e.isVideo).toList();
    final audios = _items.where((e) => !e.isVideo).toList();
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
      children: [
        _FolderCard(
          icon: Icons.video_library_outlined,
          title: _t('savedVideos'),
          subtitle: videos.isEmpty
              ? _t('savedVideosEmptyHint')
              : _t('savedCount', {'n': videos.length.toString()}),
          onTap: () => _openFolder('video'),
        ),
        const SizedBox(height: 10),
        _FolderCard(
          icon: Icons.audio_file_outlined,
          title: _t('savedAudios'),
          subtitle: audios.isEmpty
              ? _t('savedAudiosEmptyHint')
              : _t('savedCount', {'n': audios.length.toString()}),
          onTap: () => _openFolder('audio'),
        ),
        if (_loaded && _items.isEmpty) ...[
          const SizedBox(height: 32),
          Center(
            child: Text(
              _t('noSavedYet'),
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 13, color: AppColors.homeTextSecondary, height: 1.6),
            ),
          ),
        ],
      ],
    );
  }
}

class _FolderCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _FolderCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.homeCard,
      shape: AppColors.cardShape,
      elevation: 3,
      shadowColor: const Color(0x26786A5A),
      child: InkWell(
        borderRadius: BorderRadius.circular(22),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 8, 16),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: AppColors.lightControl,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Icon(icon, color: AppColors.homeText, size: 22),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: AppColors.homeText,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.homeTextTertiary,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right, color: AppColors.homeTextSecondary),
            ],
          ),
        ),
      ),
    );
  }
}

/// 单个文件夹内的列表：点一条用系统播放器预览，点删除先确认。
class SavedFolderPage extends StatefulWidget {
  /// 'video' 或 'audio'。
  final String kind;

  final PromptLibrary library;

  const SavedFolderPage({super.key, required this.kind, required this.library});

  @override
  State<SavedFolderPage> createState() => _SavedFolderPageState();
}

class _SavedFolderPageState extends State<SavedFolderPage> {
  List<SavedItem> _items = [];

  /// 当前界面文案语言（跟随 App 语言设置）。
  String get _lang => AppStrings.resolve(widget.library.settings.language);

  String _t(String key, [Map<String, String>? params]) =>
      AppStrings.text(_lang, key, params);

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final items = await SavedRecordings.instance.load();
    if (!mounted) return;
    setState(() {
      _items = items.where((e) => e.kind == widget.kind).toList();
    });
  }

  bool get _isVideo => widget.kind == 'video';

  Future<void> _preview(SavedItem item) async {
    try {
      await NativeCaptureService().previewMedia(item.path);
    } on NativeCaptureException catch (_) {
      if (!mounted) return;
      // 文件可能已被删，刷新一次去掉脏条目。
      await _refresh();
    }
  }

  /// 标题行：默认是提示词标题，点一下弹出输入框自己改。
  Future<void> _editTitle(SavedItem item) async {
    final controller =
        TextEditingController(text: item.title ?? item.promptTitle ?? '');
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.homeCard,
        title: Text(_t('savedTitle'), style: const TextStyle(fontSize: 17, color: AppColors.homeText)),
        content: TextField(
          controller: controller,
          autofocus: true,
          style: const TextStyle(color: AppColors.homeText),
          decoration: InputDecoration(
            hintText: _t('savedTitleHint'),
            hintStyle: const TextStyle(color: AppColors.homeTextTertiary),
          ),
        ),
        actions: [
          TextButton(
            style: TextButton.styleFrom(foregroundColor: AppColors.homeText),
            onPressed: () => Navigator.of(context).pop(null),
            child: Text(_t('cancel')),
          ),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: AppColors.homeText),
            onPressed: () => Navigator.of(context).pop(controller.text.trim()),
            child: Text(_t('save')),
          ),
        ],
      ),
    );
    controller.dispose();
    if (value == null || !mounted) return;
    await SavedRecordings.instance.updateTitle(
      item.id,
      value.isEmpty ? null : value,
    );
    await _refresh();
  }

  Future<void> _confirmDelete(SavedItem item) async {
    final hasAlbumCopy =
        _isVideo && item.assetId != null && item.assetId!.isNotEmpty;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.homeCard,
        title: Text(
          _t(_isVideo ? 'deleteVideoTitle' : 'deleteAudioTitle'),
          style: const TextStyle(fontSize: 17, color: AppColors.homeText),
        ),
        content: Text(
          _isVideo
              ? (hasAlbumCopy
                  ? _t('deleteVideoAlbum')
                  : _t('deleteVideoNoAlbum'))
              : _t('deleteAudioContent'),
          style: const TextStyle(color: AppColors.homeTextSecondary),
        ),
        actions: [
          TextButton(
            style: TextButton.styleFrom(foregroundColor: AppColors.homeText),
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(_t('cancel')),
          ),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: AppColors.homeText),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(_t('delete'), style: const TextStyle(color: AppColors.danger)),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    bool albumDeleted = true;
    if (hasAlbumCopy) {
      albumDeleted =
          await NativeCaptureService().deleteFromAlbum(item.assetId!);
    }
    await SavedRecordings.instance.remove(item.id);
    await _refresh();
    if (!mounted) return;
    if (hasAlbumCopy && !albumDeleted) {
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBodyBehindAppBar: true,
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        foregroundColor: AppColors.homeText,
        title: Text(
          _t(_isVideo ? 'savedVideos' : 'savedAudios'),
          style: const TextStyle(
            color: AppColors.homeText,
            fontSize: 17,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      body: GradientBackground(child: SafeArea(top: false,
        child: _items.isEmpty
            ? Center(
                child: Text(
                  _t(_isVideo ? 'noSavedVideos' : 'noSavedAudios'),
                  style: const TextStyle(
                    fontSize: 15,
                    color: AppColors.homeTextSecondary,
                  ),
                ),
              )
            : _isVideo
                ? GridView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 124, 16, 32),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 3,
                      crossAxisSpacing: 6,
                      mainAxisSpacing: 6,
                      // 格子 = 方形缩略图 + 底下时间、标题两行。
                      childAspectRatio: 0.76,
                    ),
                    itemCount: _items.length,
                    itemBuilder: (context, index) {
                      final item = _items[index];
                      return _VideoTile(
                        // 按文件路径认格子：列表增删/重排时缩略图跟着
                        // 视频走，不会串到别的视频上。
                        key: ValueKey(item.path),
                        item: item,
                        lang: _lang,
                        onTap: () => _preview(item),
                        onDelete: () => _confirmDelete(item),
                        onEditTitle: () => _editTitle(item),
                      );
                    },
                  )
                : ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 124, 16, 32),
                itemCount: _items.length,
                separatorBuilder: (_, __) => const SizedBox(height: 10),
                itemBuilder: (context, index) {
                  final item = _items[index];
                  final duration = formatRecordElapsed(
                    Duration(milliseconds: (item.duration * 1000).round()),
                  );
                  return Material(
                    color: AppColors.homeCard,
                    shape: AppColors.cardShape,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(22),
                      onTap: () => _preview(item),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
                        child: Row(
                          children: [
                            Container(
                              width: 44,
                              height: 44,
                              decoration: BoxDecoration(
                                color: AppColors.lightControl,
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: Icon(
                                _isVideo
                                    ? Icons.play_circle_outline
                                    : Icons.graphic_eq,
                                color: AppColors.homeText,
                                size: 22,
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    _formatSavedTime(item.createdAtMs, _lang),
                                    style: const TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w600,
                                      color: AppColors.homeText,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    '$duration · ${formatFileSize(item.sizeBytes, _lang)}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: AppColors.homeTextTertiary,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  GestureDetector(
                                    onTap: () => _editTitle(item),
                                    child: Text(
                                      _titleText(item, _lang),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 12,
                                        color: AppColors.homeTextTertiary,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              onPressed: () => _confirmDelete(item),
                              icon: const Icon(Icons.delete_outline, size: 20),
                              color: AppColors.homeTextSecondary,
                              tooltip: _t('delete'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
      ),
      ),
    );
  }
}

/// 已保存视频的一张拼图：缩略图 + 中央播放角标 + 右下时长 + 右上删除 ×，
/// 点一下用系统播放器看原视频。缩略图只取一次（State 里缓存 Future，
/// 列表滚动重建时不再重复调原生）。格子底下还有时间、标题两行，
/// 标题点一下可以改（默认提示词标题）。
class _VideoTile extends StatefulWidget {
  final SavedItem item;
  final String lang;
  final VoidCallback onTap;
  final VoidCallback onDelete;
  final VoidCallback onEditTitle;

  const _VideoTile({
    super.key,
    required this.item,
    required this.lang,
    required this.onTap,
    required this.onDelete,
    required this.onEditTitle,
  });

  @override
  State<_VideoTile> createState() => _VideoTileState();
}

class _VideoTileState extends State<_VideoTile> {
  late Future<Uint8List?> _thumbFuture;

  @override
  void initState() {
    super.initState();
    _thumbFuture = NativeCaptureService().getVideoThumbnail(widget.item.path);
  }

  @override
  void didUpdateWidget(_VideoTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 格子被复用给另一个视频时重新取缩略图，别显示上一个的图。
    if (oldWidget.item.path != widget.item.path) {
      _thumbFuture =
          NativeCaptureService().getVideoThumbnail(widget.item.path);
    }
  }

  @override
  Widget build(BuildContext context) {
    final duration = formatRecordElapsed(
      Duration(milliseconds: (widget.item.duration * 1000).round()),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Material(
            color: AppColors.homeCard,
            borderRadius: BorderRadius.circular(20),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: widget.onTap,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  FutureBuilder<Uint8List?>(
                    future: _thumbFuture,
                    builder: (context, snapshot) {
                      final bytes = snapshot.data;
                      if (bytes != null) {
                        return Image.memory(bytes, fit: BoxFit.cover);
                      }
                      return Container(
                        color: AppColors.graphite,
                        child: const Center(
                          child: Icon(
                            Icons.play_circle_outline,
                            color: AppColors.accent,
                            size: 28,
                          ),
                        ),
                      );
                    },
                  ),
                  Center(
                    child: Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.45),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.play_arrow,
                        color: Colors.white,
                        size: 18,
                      ),
                    ),
                  ),
                  Positioned(
                    right: 6,
                    bottom: 6,
                    child: Container(
                      padding:
                          const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.65),
                                  borderRadius: BorderRadius.circular(22),
                      ),
                      child: Text(
                        duration,
                        style:
                            const TextStyle(color: Colors.white, fontSize: 10),
                      ),
                    ),
                  ),
                  Positioned(
                    right: 4,
                    top: 4,
                    child: GestureDetector(
                      onTap: widget.onDelete,
                      child: Container(
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.55),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.close,
                          color: Colors.white,
                          size: 14,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          _formatSavedTime(widget.item.createdAtMs, widget.lang),
          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.homeText),
        ),
        GestureDetector(
          onTap: widget.onEditTitle,
          child: Text(
            _titleText(widget.item, widget.lang),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 11,
              color: AppColors.homeTextSecondary,
            ),
          ),
        ),
      ],
    );
  }
}
