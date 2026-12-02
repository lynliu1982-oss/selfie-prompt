import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../app/app_theme.dart';
import '../capture/native_capture.dart';
import '../capture/record_format.dart';
import '../data/saved_recordings.dart';

String _formatSavedTime(int createdAtMs) {
  final dt = DateTime.fromMillisecondsSinceEpoch(createdAtMs);
  final minute = dt.minute.toString().padLeft(2, '0');
  return '${dt.month}月${dt.day}日 ${dt.hour}:$minute';
}

/// 录制地点行文案：有地点显示地名，没记过显示“未记录，点一下填”。
String _locationText(SavedItem item) {
  final location = item.location?.trim();
  if (location != null && location.isNotEmpty) return '📍 $location';
  return '📍 未记录，点一下填';
}

/// 首页“已保存”标签：两个文件夹——已保存的视频 / 已保存的音频。
class SavedPage extends StatefulWidget {
  const SavedPage({super.key});

  @override
  State<SavedPage> createState() => _SavedPageState();
}

class _SavedPageState extends State<SavedPage> {
  List<SavedItem> _items = [];
  bool _loaded = false;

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
        builder: (_) => SavedFolderPage(kind: kind),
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
          title: '已保存的视频',
          subtitle: videos.isEmpty
              ? '录完像点保存，就会留在这里'
              : '共 ${videos.length} 条',
          onTap: () => _openFolder('video'),
        ),
        const SizedBox(height: 10),
        _FolderCard(
          icon: Icons.audio_file_outlined,
          title: '已保存的音频',
          subtitle: audios.isEmpty
              ? '录完音点保存，就会留在这里'
              : '共 ${audios.length} 条',
          onTap: () => _openFolder('audio'),
        ),
        if (_loaded && _items.isEmpty) ...[
          const SizedBox(height: 32),
          const Center(
            child: Text(
              '还没有保存的录制\n录像或录音结束后点“保存”即可收藏到这里',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: AppColors.textSecondary, height: 1.6),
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
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 8, 16),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: AppColors.accent.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: AppColors.accent, size: 22),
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
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.textTertiary,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right, color: AppColors.textSecondary),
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

  const SavedFolderPage({super.key, required this.kind});

  @override
  State<SavedFolderPage> createState() => _SavedFolderPageState();
}

class _SavedFolderPageState extends State<SavedFolderPage> {
  List<SavedItem> _items = [];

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
    } on NativeCaptureException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message)),
      );
      // 文件可能已被删，刷新一次去掉脏条目。
      await _refresh();
    }
  }

  /// 录制地点行：有地点显示地名，没记过显示“未记录，点一下填”，
  /// 点一下弹出输入框手动填（比如老视频怡保城那条）。
  Future<void> _editLocation(SavedItem item) async {
    final controller = TextEditingController(text: item.location ?? '');
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: const Text('录制地点', style: TextStyle(fontSize: 17)),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: '比如：怡保城'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(null),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(controller.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (value == null || !mounted) return;
    await SavedRecordings.instance.updateLocation(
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
        backgroundColor: AppColors.surface,
        title: Text(
          '删除这条${_isVideo ? '视频' : '音频'}',
          style: const TextStyle(fontSize: 17),
        ),
        content: Text(
          _isVideo
              ? (hasAlbumCopy
                  ? '同时删除相册里的副本。'
                  : '相册里没有这条视频的副本，只删除 App 内的这一条。')
              : '删除后文件无法恢复。',
        ),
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
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('已删除 App 内的这一条，相册副本未删（需要完整相册权限）'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_isVideo ? '已保存的视频' : '已保存的音频'),
      ),
      body: SafeArea(
        child: _items.isEmpty
            ? Center(
                child: Text(
                  _isVideo ? '还没有保存的视频' : '还没有保存的音频',
                  style: const TextStyle(
                    fontSize: 15,
                    color: AppColors.textSecondary,
                  ),
                ),
              )
            : _isVideo
                ? GridView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 3,
                      crossAxisSpacing: 6,
                      mainAxisSpacing: 6,
                      // 格子 = 方形缩略图 + 底下时间、地点两行。
                      childAspectRatio: 0.76,
                    ),
                    itemCount: _items.length,
                    itemBuilder: (context, index) {
                      final item = _items[index];
                      return _VideoTile(
                        item: item,
                        onTap: () => _preview(item),
                        onDelete: () => _confirmDelete(item),
                        onEditLocation: () => _editLocation(item),
                      );
                    },
                  )
                : ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                itemCount: _items.length,
                separatorBuilder: (_, __) => const SizedBox(height: 10),
                itemBuilder: (context, index) {
                  final item = _items[index];
                  final duration = formatRecordElapsed(
                    Duration(milliseconds: (item.duration * 1000).round()),
                  );
                  return Material(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(16),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(16),
                      onTap: () => _preview(item),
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
                              child: Icon(
                                _isVideo
                                    ? Icons.play_circle_outline
                                    : Icons.graphic_eq,
                                color: AppColors.accent,
                                size: 22,
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    _formatSavedTime(item.createdAtMs),
                                    style: const TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    '$duration · ${formatFileSize(item.sizeBytes)}'
                                    '${item.promptTitle != null && item.promptTitle!.isNotEmpty ? ' · ${item.promptTitle}' : ''}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: AppColors.textTertiary,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  GestureDetector(
                                    onTap: () => _editLocation(item),
                                    child: Text(
                                      _locationText(item),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 12,
                                        color: AppColors.textTertiary,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              onPressed: () => _confirmDelete(item),
                              icon: const Icon(Icons.delete_outline, size: 20),
                              color: AppColors.textSecondary,
                              tooltip: '删除',
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
      ),
    );
  }
}

/// 已保存视频的一张拼图：缩略图 + 中央播放角标 + 右下时长 + 右上删除 ×，
/// 点一下用系统播放器看原视频。缩略图只取一次（State 里缓存 Future，
/// 列表滚动重建时不再重复调原生）。格子底下还有时间、地点两行，
/// 地点点一下可以手动填（老视频没有记过地点）。
class _VideoTile extends StatefulWidget {
  final SavedItem item;
  final VoidCallback onTap;
  final VoidCallback onDelete;
  final VoidCallback onEditLocation;

  const _VideoTile({
    required this.item,
    required this.onTap,
    required this.onDelete,
    required this.onEditLocation,
  });

  @override
  State<_VideoTile> createState() => _VideoTileState();
}

class _VideoTileState extends State<_VideoTile> {
  late final Future<Uint8List?> _thumbFuture;

  @override
  void initState() {
    super.initState();
    _thumbFuture = NativeCaptureService().getVideoThumbnail(widget.item.path);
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
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(12),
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
                        color: AppColors.surface,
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
                        borderRadius: BorderRadius.circular(4),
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
          _formatSavedTime(widget.item.createdAtMs),
          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
        ),
        GestureDetector(
          onTap: widget.onEditLocation,
          child: Text(
            _locationText(widget.item),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 11,
              color: AppColors.textSecondary,
            ),
          ),
        ),
      ],
    );
  }
}
