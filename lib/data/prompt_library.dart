import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 一条提示词。
class PromptItem {
  final String id;
  final String title;
  final String text;
  final DateTime updatedAt;
  final List<String> tags;

  PromptItem({
    required this.id,
    required this.title,
    required this.text,
    DateTime? updatedAt,
    this.tags = const [],
  }) : updatedAt = updatedAt ?? DateTime.now();

  /// 句数（与展示分句规则一致）。
  int get sentenceCount {
    final count = RegExp(r'[。！？!?\n；;]').allMatches(text).length;
    return count == 0 ? 1 : count;
  }

  String get preview {
    final flat = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return flat.length > 40 ? '${flat.substring(0, 40)}…' : flat;
  }

  PromptItem copyWith({String? title, String? text, DateTime? updatedAt, List<String>? tags}) =>
      PromptItem(
        id: id,
        title: title ?? this.title,
        text: text ?? this.text,
        updatedAt: updatedAt ?? this.updatedAt,
        tags: tags ?? this.tags,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'tags': tags,
        'title': title,
        'text': text,
        'updatedAt': updatedAt.toIso8601String(),
      };

  factory PromptItem.fromJson(Map<String, dynamic> json) => PromptItem(
        id: json['id'] as String,
        tags: (json['tags'] as List? ?? []).whereType<String>().toList(),
        title: json['title'] as String? ?? '未命名',
        text: json['text'] as String? ?? '',
        updatedAt: DateTime.tryParse(json['updatedAt'] as String? ?? ''),
      );
}

/// 提词显示设置。
class AppSettings {
  /// 提示词字号。
  final double fontSize;

  /// 前置镜头镜像。
  final bool mirror;

  /// 自动滚动跟随。
  final bool autoScroll;

  const AppSettings({
    this.fontSize = 24,
    this.mirror = true,
    this.autoScroll = true,
  });

  AppSettings copyWith({double? fontSize, bool? mirror, bool? autoScroll}) =>
      AppSettings(
        fontSize: fontSize ?? this.fontSize,
        mirror: mirror ?? this.mirror,
        autoScroll: autoScroll ?? this.autoScroll,
      );

  Map<String, dynamic> toJson() => {
        'fontSize': fontSize,
        'mirror': mirror,
        'autoScroll': autoScroll,
      };

  factory AppSettings.fromJson(Map<String, dynamic> json) => AppSettings(
        fontSize: (json['fontSize'] as num?)?.toDouble() ?? 24,
        mirror: json['mirror'] as bool? ?? true,
        autoScroll: json['autoScroll'] as bool? ?? true,
      );
}

/// 本地提示词库 + 设置（SharedPreferences 持久化）。
class PromptLibrary extends ChangeNotifier {
  static const _kPrompts = 'prompt_library_items';
  static const _kSettings = 'prompt_library_settings';

  final SharedPreferences _prefs;
  List<PromptItem> _items;
  AppSettings _settings;

  PromptLibrary._(this._prefs, this._items, this._settings);

  List<PromptItem> get items => List.unmodifiable(_items);
  bool get showReview => !(_prefs.getBool('review_dismissed') ?? false);
  List<String> get tags => _prefs.getStringList('prompt_tags') ?? [];

  Future<void> dismissReview() async {
    await _prefs.setBool('review_dismissed', true);
    notifyListeners();
  }

  Future<void> addTag(String tag) async {
    final current = tags;
    if (current.contains(tag)) return;
    await _prefs.setStringList('prompt_tags', [...current, tag]);
    notifyListeners();
  }

  AppSettings get settings => _settings;

  /// 加载本地数据；首次启动注入示例提示词。
  static Future<PromptLibrary> load() async {
    final prefs = await SharedPreferences.getInstance();
    final rawItems = prefs.getString(_kPrompts);
    final rawSettings = prefs.getString(_kSettings);

    List<PromptItem> items;
    if (rawItems == null) {
      items = [_sample()];
    } else {
      items = (jsonDecode(rawItems) as List)
          .map((e) => PromptItem.fromJson(e as Map<String, dynamic>))
          .toList();
    }

    final settings = rawSettings == null
        ? const AppSettings()
        : AppSettings.fromJson(
            jsonDecode(rawSettings) as Map<String, dynamic>,
          );

    final library = PromptLibrary._(prefs, items, settings);
    if (rawItems == null) await library._persistItems();
    return library;
  }

  PromptItem? byId(String id) {
    for (final item in _items) {
      if (item.id == id) return item;
    }
    return null;
  }

  /// 新增或更新（按 id 匹配）。
  Future<void> upsert(PromptItem item) async {
    final index = _items.indexWhere((e) => e.id == item.id);
    if (index >= 0) {
      _items[index] = item.copyWith(updatedAt: DateTime.now());
    } else {
      _items.insert(0, item);
    }
    await _persistItems();
    notifyListeners();
  }

  Future<void> delete(String id) async {
    _items.removeWhere((e) => e.id == id);
    await _persistItems();
    notifyListeners();
  }

  Future<void> updateSettings(AppSettings settings) async {
    _settings = settings;
    await _prefs.setString(_kSettings, jsonEncode(settings.toJson()));
    notifyListeners();
  }

  /// 恢复示例提示词（重复调用不会产生重复项，按固定 id）。
  Future<void> restoreSample() async {
    await upsert(_sample());
  }

  Future<void> _persistItems() => _prefs.setString(
        _kPrompts,
        jsonEncode(_items.map((e) => e.toJson()).toList()),
      );

  static PromptItem _sample() => PromptItem(
        id: 'sample-self-intro',
        title: '自我介绍',
        text: '大家好，欢迎来到我的自拍介绍。\n'
            '今天想和你聊聊我最近在做的项目。\n'
            '我平时喜欢拍照、剪辑视频，也乐于尝试新的工具。\n'
            '如果你喜欢这类内容，记得点个关注。\n'
            '我们下期再见，拜拜。',
        updatedAt: DateTime(2026, 1, 1),
      );
}
