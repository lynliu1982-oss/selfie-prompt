import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'local_file.dart';

/// 已保存的录制（视频 mp4 / 音频 m4a）：只记台账，文件本身留在沙盒 Documents。
/// 视频另有一份在系统相册（保存时写入）；从文件夹删除时，相册副本也一起删
/// （需要完整相册权限，删失败时只删 App 内这一条并提示用户）。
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

  /// 标题：保存时默认取提示词标题，之后可自己改（点标题行编辑）。
  /// 老条目没有 title 时显示 promptTitle。
  final String? title;

  /// 旧版录制地点：不再写入、不再显示，只为兼容老台账保留读入。
  final String? location;

  const SavedItem({
    required this.id,
    required this.kind,
    required this.path,
    this.assetId,
    required this.duration,
    required this.sizeBytes,
    required this.createdAtMs,
    this.promptTitle,
    this.title,
    this.location,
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
        'title': title,
        'location': location,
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
      title: (json['title'] as String?)?.trim().isEmpty == true
          ? null
          : (json['title'] as String?)?.trim(),
      // 老台账的 location 只读入保留，不再显示。
      location: (json['location'] as String?)?.trim().isEmpty == true
          ? null
          : (json['location'] as String?)?.trim(),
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

  // Keep unavailable entries in the index. An iOS update can move Documents.
  static const _channel = MethodChannel('selfie_prompt/capture');
  final _unavailable = <SavedItem>[];
  final _unparsed = <dynamic>[];
  String? _documents;

  Future<List<SavedItem>>? _loading;
  Future<List<SavedItem>> load() =>
      _loading ??= _read().whenComplete(() => _loading = null);

  Future<List<SavedItem>> _read() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    final available = <String,SavedItem>{};
    final unavailable = <String,SavedItem>{};
    final unparsed = <dynamic>[];
    String? docs;
    try {
      docs = await _channel.invokeMethod<String>('getDocumentsDir');
    } catch (_) {
      // Keep the original paths if the platform channel isn't ready.
    }
    if (docs != null && docs.isEmpty) docs = null;
    List<dynamic> entries = [];
    if (raw != null && raw.isNotEmpty) {
      try {
        entries = jsonDecode(raw) as List<dynamic>;
      } catch (_) {
        if (!prefs.containsKey('saved_recordings_unreadable')) {
          await prefs.setString('saved_recordings_unreadable',raw);
        }
      }
    }
    for (final entry in entries) {
      try {
        final json = Map<String,dynamic>.from(entry as Map);
        final name = (json['path'] as String).split('/').last;
        if (name.isEmpty || name == '.' || name == '..') throw const FormatException();
        if (docs != null) json['path'] = '$docs/$name';
        final item = SavedItem.fromJson(json);
        if (item.id.isEmpty) throw const FormatException();
        if (await localFileExists(item.path)) {
          available[name] = item;
        } else {
          unavailable[name] = item;
        }
      } catch (_) {
        unparsed.add(entry);
      }
    }

    // Rebuild lost rows from playable recordings, never from the Photos library.
    var recovered = false;
    if (docs != null) {
      try {
        final found = await _channel.invokeListMethod<dynamic>(
          'recoverRecordings', {'known': available.keys.toList()},
        );
        for (final row in found ?? const []) {
          final json = Map<String,dynamic>.from(row as Map);
          final name = json['id'] as String;
          if (available.containsKey(name) || name.contains('/') ||
              json['path'] != '$docs/$name') continue;
          available[name] = unavailable.remove(name) ?? SavedItem.fromJson(json);
          recovered = true;
        }
      } on PlatformException {
        // Retry at next load without removing old records.
      } on MissingPluginException {
        // No native media scanner on web.
      }
    }
    _documents = docs;
    _unavailable..clear()..addAll(unavailable.values);
    _unparsed..clear()..addAll(unparsed);
    _items = available.values.toList()
      ..sort((a,b) => b.createdAtMs.compareTo(a.createdAtMs));
    _loaded = true;
    if (recovered) await _persist();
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
    if (!_loaded || _loading != null) await load();
    _unavailable.removeWhere((e) => e.id == item.id);
    _items.removeWhere((e) => e.id == item.id);
    _items.insert(0, item);
    await _persist();
  }

  /// 改一条的标题（null / 空字符串当作清空，回退显示提示词标题）；
  /// 只改台账，不碰文件。
  Future<void> updateTitle(String id, String? title) async {
    if (!_loaded || _loading != null) await load();
    final index = _items.indexWhere((e) => e.id == id);
    if (index < 0) return;
    final item = _items[index];
    final trimmed = title?.trim();
    _items[index] = SavedItem(
      id: item.id,
      kind: item.kind,
      path: item.path,
      assetId: item.assetId,
      duration: item.duration,
      sizeBytes: item.sizeBytes,
      createdAtMs: item.createdAtMs,
      promptTitle: item.promptTitle,
      title: (trimmed == null || trimmed.isEmpty) ? null : trimmed,
      location: item.location,
    );
    await _persist();
  }

  /// 删除一条：删台账 + 删沙盒文件；相册副本由调用方先调原生删
  /// （deleteFromAlbum），这里不碰相册。
  Future<void> remove(String id) async {
    if (!_loaded || _loading != null) await load();
    final index = _items.indexWhere((e) => e.id == id);
    if (index < 0) return;
    final item = _items.removeAt(index);
    await _persist();
    await localFileDelete(item.path);
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _key,
      jsonEncode([
        for (final item in [..._items, ..._unavailable])
          {
            ...item.toJson(),
            if (_documents != null && item.path.startsWith('$_documents/'))
              'path': item.path.split('/').last,
          },
        ..._unparsed,
      ]),
    );
  }
}
