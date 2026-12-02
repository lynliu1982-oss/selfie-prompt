import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

/// 已保存的录制（视频 mp4 / 音频 m4a）：只记台账，文件本身留在沙盒 Documents。
/// 视频另有一份在系统相册（保存时写入）；从文件夹删除只删 App 内文件与台账，
/// 相册里的副本保留（删除相册需要另外申请完整相册权限，不在此做）。
class SavedItem {
  /// 唯一标识：用文件名（prompt_capture_xxx.mp4 / prompt_audio_xxx.m4a）。
  final String id;

  /// 'video' 或 'audio'。
  final String kind;

  /// 应用 Documents 目录下的绝对路径。
  final String path;

  /// 相册资产标识（视频已存相册时才有）。
  final String? assetId;

  /// 时长（秒）。
  final double duration;

  /// 文件大小（字节）。
  final int sizeBytes;

  /// 保存时间（毫秒时间戳）。
  final int createdAtMs;

  /// 录制时用的提示词标题（可空）。
  final String? promptTitle;

  const SavedItem({
    required this.id,
    required this.kind,
    required this.path,
    this.assetId,
    required this.duration,
    required this.sizeBytes,
    required this.createdAtMs,
    this.promptTitle,
  });

  bool get isVideo => kind == 'video';

  Map<String, dynamic> toJson() => {
        'id': id,
        'kind': kind,
        'path': path,
        'assetId': assetId,
        'duration': duration,
        'sizeBytes': sizeBytes,
        'createdAtMs': createdAtMs,
        'promptTitle': promptTitle,
      };

  factory SavedItem.fromJson(Map<String, dynamic> json) {
    return SavedItem(
      id: (json['id'] as String? ?? '').trim(),
      kind: (json['kind'] as String? ?? '').trim(),
      path: (json['path'] as String? ?? '').trim(),
      assetId: json['assetId'] as String?,
      duration: (json['duration'] as num? ?? 0).toDouble(),
      sizeBytes: (json['sizeBytes'] as num? ?? 0).toInt(),
      createdAtMs: (json['createdAtMs'] as num? ?? 0).toInt(),
      promptTitle: json['promptTitle'] as String?,
    );
  }
}

/// 已保存录制的台账（SharedPreferences 存 JSON 列表）。
/// 首页“已保存”标签的两个文件夹（视频 / 音频）都读这里。
class SavedRecordings {
  static const _key = 'saved_recordings_v1';

  SavedRecordings._();

  static final SavedRecordings instance = SavedRecordings._();

  List<SavedItem> _items = [];
  bool _loaded = false;

  /// 读出台账，并去掉文件已不存在的脏条目。
  Future<List<SavedItem>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    final items = <SavedItem>[];
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final entry in decoded) {
            if (entry is Map<String, dynamic>) {
              final item = SavedItem.fromJson(entry);
              if (item.id.isNotEmpty && item.path.isNotEmpty) {
                items.add(item);
              }
            } else if (entry is Map) {
              final item = SavedItem.fromJson(
                entry.map((k, v) => MapEntry(k.toString(), v)),
              );
              if (item.id.isNotEmpty && item.path.isNotEmpty) {
                items.add(item);
              }
            }
          }
        }
      } catch (_) {
        // 台账损坏时清空重建，不阻塞首页。
        items.clear();
      }
    }
    final kept = <SavedItem>[];
    for (final item in items) {
      if (await File(item.path).exists()) kept.add(item);
    }
    kept.sort((a, b) => b.createdAtMs.compareTo(a.createdAtMs));
    _items = kept;
    _loaded = true;
    await _persist();
    return List.unmodifiable(_items);
  }

  List<SavedItem> get items {
    assert(_loaded, 'SavedRecordings.load() must be called first');
    return List.unmodifiable(_items);
  }

  List<SavedItem> itemsOf(String kind) =>
      _items.where((item) => item.kind == kind).toList();

  int countOf(String kind) =>
      _items.where((item) => item.kind == kind).length;

  Future<void> add(SavedItem item) async {
    if (!_loaded) await load();
    _items.removeWhere((e) => e.id == item.id);
    _items.insert(0, item);
    await _persist();
  }

  /// 删除一条：删台账 + 删沙盒文件；相册副本（视频）保留。
  Future<void> remove(String id) async {
    if (!_loaded) await load();
    final index = _items.indexWhere((e) => e.id == id);
    if (index < 0) return;
    final item = _items.removeAt(index);
    await _persist();
    try {
      await File(item.path).delete();
    } catch (_) {
      // 文件已不在了也算删完。
    }
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _key,
      jsonEncode(_items.map((e) => e.toJson()).toList()),
    );
  }
}
