import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 一条提示词。
class PromptItem {
  final String id;
  final String title;
  final String text;
  final DateTime updatedAt;

  PromptItem({
    required this.id,
    required this.title,
    required this.text,
    DateTime? updatedAt,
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

  PromptItem copyWith({String? title, String? text, DateTime? updatedAt}) =>
      PromptItem(
        id: id,
        title: title ?? this.title,
        text: text ?? this.text,
        updatedAt: updatedAt ?? this.updatedAt,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'text': text,
        'updatedAt': updatedAt.toIso8601String(),
      };

  factory PromptItem.fromJson(Map<String, dynamic> json) => PromptItem(
        id: json['id'] as String,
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

  /// 全 App 系统级语言：界面文案与识别语种都跟它走；'system' 为跟随系统，
  /// 其余为语言码（zh-Hans / zh-Hant / en / ja / ko / es / fr / de / pt / ru / ar）。
  final String language;

  /// 拍摄页提示板黑色底色的深浅（0.0–0.90），0 = 全透，越大字越清楚、镜头越暗。
  final double sheetOpacity;

  /// 默认提示词开关：开 = 首页有内置 150 字示例，可删；关 = 首页没有。
  final bool showDefaultPrompt;

  const AppSettings({
    this.fontSize = 24,
    this.mirror = true,
    this.autoScroll = true,
    this.language = 'system',
    this.sheetOpacity = 0.30,
    this.showDefaultPrompt = true,
  });

  AppSettings copyWith({
    double? fontSize,
    bool? mirror,
    bool? autoScroll,
    String? language,
    double? sheetOpacity,
    bool? showDefaultPrompt,
  }) =>
      AppSettings(
        fontSize: fontSize ?? this.fontSize,
        mirror: mirror ?? this.mirror,
        autoScroll: autoScroll ?? this.autoScroll,
        language: language ?? this.language,
        sheetOpacity: sheetOpacity ?? this.sheetOpacity,
        showDefaultPrompt: showDefaultPrompt ?? this.showDefaultPrompt,
      );

  Map<String, dynamic> toJson() => {
        'fontSize': fontSize,
        'mirror': mirror,
        'autoScroll': autoScroll,
        'language': language,
        'sheetOpacity': sheetOpacity,
        'showDefaultPrompt': showDefaultPrompt,
      };

  factory AppSettings.fromJson(Map<String, dynamic> json) => AppSettings(
        fontSize: (json['fontSize'] as num?)?.toDouble() ?? 24,
        mirror: json['mirror'] as bool? ?? true,
        autoScroll: json['autoScroll'] as bool? ?? true,
        language: json['language'] as String? ?? 'system',
        sheetOpacity: ((json['sheetOpacity'] as num?)?.toDouble() ?? 0.30)
            .clamp(0.0, 0.90),
        showDefaultPrompt: json['showDefaultPrompt'] as bool? ?? true,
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
  AppSettings get settings => _settings;

  /// 加载本地数据；首次启动注入示例提示词。
  static Future<PromptLibrary> load() async {
    final prefs = await SharedPreferences.getInstance();
    final rawItems = prefs.getString(_kPrompts);
    final rawSettings = prefs.getString(_kSettings);

    final settings = rawSettings == null
        ? const AppSettings()
        : AppSettings.fromJson(
            jsonDecode(rawSettings) as Map<String, dynamic>,
          );

    List<PromptItem> items;
    if (rawItems == null) {
      // 首次安装：默认提示词开关开着才注入示例，关着首页就是空的。
      items = settings.showDefaultPrompt ? [_sample()] : [];
    } else {
      items = (jsonDecode(rawItems) as List)
          .map((e) => PromptItem.fromJson(e as Map<String, dynamic>))
          .toList();
    }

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
    // 首页删掉示例条，默认提示词开关跟着关，保持两边一致。
    if (id == 'sample-self-intro' && _settings.showDefaultPrompt) {
      await updateSettings(_settings.copyWith(showDefaultPrompt: false));
    }
    notifyListeners();
  }

  Future<void> updateSettings(AppSettings settings) async {
    _settings = settings;
    await _prefs.setString(_kSettings, jsonEncode(settings.toJson()));
    notifyListeners();
  }

  /// 恢复示例提示词（重复调用不会产生重复项，按固定 id）。
  /// 恢复时默认提示词开关跟着开，保持两边一致。
  Future<void> restoreSample() async {
    await upsert(_sample());
    if (!_settings.showDefaultPrompt) {
      await updateSettings(_settings.copyWith(showDefaultPrompt: true));
    }
  }

  Future<void> _persistItems() => _prefs.setString(
        _kPrompts,
        jsonEncode(_items.map((e) => e.toJson()).toList()),
      );

  /// 默认提示词示例：正好 150 字（不含标点），只在首页库里出现，设置页不展示全文。
  static PromptItem _sample() => PromptItem(
        id: 'sample-self-intro',
        title: '自我介绍',
        text: '大家好，欢迎来到我的频道，我是你们的新朋友。今天想和大家聊聊，我为什么开始拍视频。其实我一直喜欢记录生活，喜欢把看到的风景，听到的故事，还有遇到的人，都用镜头留下来。拍视频对我来说，不只是记录，更是一种分享。希望我的视频，能给你带来一点快乐，一点启发，或者一点陪伴。如果你喜欢这样的内容，记得点个关注，点个赞，我们下期再见。期待和你们一起成长。',
        updatedAt: DateTime(2026, 1, 1),
      );
}
