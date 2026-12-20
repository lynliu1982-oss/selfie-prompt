import 'dart:convert';
import 'dart:ui' show Rect;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../i18n/app_strings.dart';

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
    final count = text
        .split(RegExp(r'[。！？!?؟.\n；;]+'))
        .where((piece) => piece.trim().isNotEmpty)
        .length;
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

  /// 提示词面板位置/大小（占屏幕宽高的比例，0–1）；四个都为 null 时
  /// 面板贴底半屏（默认）。左上角标拖动移动、右上角标拖动缩放后记住。
  // Normalized within the landscape area beside the recording controls.
  final Rect? landscapeBoard;
  final double? panelLeft;
  final double? panelTop;
  final double? panelWidth;
  final double? panelHeight;

  const AppSettings({
    this.fontSize = 24,
    this.mirror = true,
    this.autoScroll = true,
    this.language = 'system',
    this.sheetOpacity = 0.30,
    this.showDefaultPrompt = true,
    this.landscapeBoard,
    this.panelLeft,
    this.panelTop,
    this.panelWidth,
    this.panelHeight,
  });

  bool get hasPanelRect =>
      panelLeft != null &&
      panelTop != null &&
      panelWidth != null &&
      panelHeight != null;

  AppSettings copyWith({
    double? fontSize,
    bool? mirror,
    bool? autoScroll,
    String? language,
    double? sheetOpacity,
    bool? showDefaultPrompt,
    Rect? landscapeBoard,
    bool resetLandscape = false,
    double? panelLeft,
    double? panelTop,
    double? panelWidth,
    double? panelHeight,
    bool clearPanelRect = false,
  }) =>
      AppSettings(
        fontSize: fontSize ?? this.fontSize,
        mirror: mirror ?? this.mirror,
        autoScroll: autoScroll ?? this.autoScroll,
        language: language ?? this.language,
        sheetOpacity: sheetOpacity ?? this.sheetOpacity,
        showDefaultPrompt: showDefaultPrompt ?? this.showDefaultPrompt,
        landscapeBoard: resetLandscape ? null : (landscapeBoard ?? this.landscapeBoard),
        panelLeft: clearPanelRect ? null : (panelLeft ?? this.panelLeft),
        panelTop: clearPanelRect ? null : (panelTop ?? this.panelTop),
        panelWidth: clearPanelRect ? null : (panelWidth ?? this.panelWidth),
        panelHeight:
            clearPanelRect ? null : (panelHeight ?? this.panelHeight),
      );

  Map<String, dynamic> toJson() => {
        'fontSize': fontSize,
        'mirror': mirror,
        'autoScroll': autoScroll,
        'language': language,
        'sheetOpacity': sheetOpacity,
        'showDefaultPrompt': showDefaultPrompt,
        if (landscapeBoard case final rect?)
          'landscapeBoard': [rect.left, rect.top, rect.width, rect.height],
        'panelLeft': panelLeft,
        'panelTop': panelTop,
        'panelWidth': panelWidth,
        'panelHeight': panelHeight,
      };

  factory AppSettings.fromJson(Map<String, dynamic> json) => AppSettings(
        fontSize: (json['fontSize'] as num?)?.toDouble() ?? 24,
        mirror: json['mirror'] as bool? ?? true,
        autoScroll: json['autoScroll'] as bool? ?? true,
        language: json['language'] as String? ?? 'system',
        sheetOpacity: ((json['sheetOpacity'] as num?)?.toDouble() ?? 0.30)
            .clamp(0.0, 0.90),
        showDefaultPrompt: json['showDefaultPrompt'] as bool? ?? true,
        landscapeBoard: switch (json['landscapeBoard']) {
          [num x, num y, num w, num h] =>
            Rect.fromLTWH(x.toDouble(), y.toDouble(), w.toDouble(), h.toDouble()),
          _ => null,
        },
        panelLeft: (json['panelLeft'] as num?)?.toDouble(),
        panelTop: (json['panelTop'] as num?)?.toDouble(),
        panelWidth: (json['panelWidth'] as num?)?.toDouble(),
        panelHeight: (json['panelHeight'] as num?)?.toDouble(),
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
      // 示例语言跟着解析后的系统/App 语言走。
      items = settings.showDefaultPrompt ? [_sampleFor(settings)] : [];
    } else {
      items = (jsonDecode(rawItems) as List)
          .map((e) => PromptItem.fromJson(e as Map<String, dynamic>))
          .toList();
    }

    final library = PromptLibrary._(prefs, items, settings);
    // 系统语言变了、或旧版只有中文示例时，没改过的示例在启动时换成当前语言。
    final sampleSynced = library._syncBuiltInSampleLanguage();
    if (rawItems == null || sampleSynced) await library._persistItems();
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
    // 语言切换时，没改过的内置示例跟着换；改过的保留，删掉的不复活。
    if (_syncBuiltInSampleLanguage()) {
      await _persistItems();
    }
    notifyListeners();
  }

  /// 恢复示例提示词（重复调用不会产生重复项，按固定 id）。
  /// 恢复时默认提示词开关跟着开，保持两边一致。
  Future<void> restoreSample() async {
    await upsert(_sampleFor(_settings));
    if (!_settings.showDefaultPrompt) {
      await updateSettings(_settings.copyWith(showDefaultPrompt: true));
    }
  }

  Future<void> _persistItems() => _prefs.setString(
        _kPrompts,
        jsonEncode(_items.map((e) => e.toJson()).toList()),
      );

  /// 把没改过的内置示例同步成当前语言；返回是否真的换了文案。
  bool _syncBuiltInSampleLanguage() {
    final index = _items.indexWhere((e) => e.id == 'sample-self-intro');
    if (index < 0) return false;
    final current = _items[index];
    if (!AppStrings.isBuiltInSample(current.title, current.text)) {
      return false;
    }
    final target = _sampleFor(_settings);
    if (current.title == target.title && current.text == target.text) {
      return false;
    }
    _items[index] = PromptItem(
      id: current.id,
      title: target.title,
      text: target.text,
      updatedAt: current.updatedAt,
    );
    return true;
  }

  /// 默认提示词示例：语言跟着解析后的系统/App 语言走。
  /// 中文正文正好 150 字（不含标点）；只在首页库里出现，设置页不展示全文。
  static PromptItem _sampleFor(AppSettings settings) {
    final sample =
        AppStrings.samplePrompt(AppStrings.resolve(settings.language));
    return PromptItem(
      id: 'sample-self-intro',
      title: sample.title,
      text: sample.body,
      updatedAt: DateTime(2026, 1, 1),
    );
  }
}
