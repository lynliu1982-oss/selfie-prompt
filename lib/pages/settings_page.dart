import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../app/app_theme.dart';
import '../data/prompt_library.dart';
import '../i18n/app_strings.dart';

/// 设置页（首页右上角小齿轮）：只留 5 项——字号滑轨、提示板透明度滑轨、
/// 前置镜头镜像、跟随朗读滚动、语言（12 个直接列出来当按钮）、默认提示词开关。
/// 其他（提示词数量、恢复示例、权限说明、关于版本）已删。
class SettingsPage extends StatefulWidget {
  final PromptLibrary library;

  const SettingsPage({super.key, required this.library});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  PromptLibrary get _library => widget.library;

  /// 当前界面文案语言（跟随 App 语言设置）。
  String get _lang => AppStrings.resolve(_library.settings.language);

  String _t(String key, [Map<String, String>? params]) =>
      AppStrings.text(_lang, key, params);

  Future<void> _update(AppSettings next) async {
    await _library.updateSettings(next);
    if (mounted) setState(() {});
  }

  /// 默认提示词开关：开 = 恢复示例条，关 = 删掉示例条。
  Future<void> _toggleDefaultPrompt(bool value) async {
    final s = _library.settings;
    if (value) {
      await _update(s.copyWith(showDefaultPrompt: true));
      // 只有首页还没有示例条时才恢复，避免覆盖用户改过的示例文案。
      if (_library.byId('sample-self-intro') == null) {
        await _library.restoreSample();
      }
    } else {
      await _update(s.copyWith(showDefaultPrompt: false));
      await _library.delete('sample-self-intro');
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final s = _library.settings;

    return Scaffold(
      extendBodyBehindAppBar: true,
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        foregroundColor: AppColors.homeText,
        iconTheme: const IconThemeData(color: AppColors.homeText),
        title: Text(_t('settings'), style: const TextStyle(color: AppColors.homeText))),
      body: GradientBackground(child: ListView(
        padding: const EdgeInsets.fromLTRB(14, 124, 14, 36),
        children: <Widget>[
          if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS)
            ListTile(
              leading: const Icon(Icons.workspace_premium, color: Color(0xFFF59E0B)),
              title: const Text('Teleprompter Pro'),
              onTap: () => const MethodChannel('selfie_prompt/intro').invokeMethod<void>('plans', _lang),
            ),
          _SliderTile(
            title: _t('fontSize'),
            subtitle: _t('fontSizeHint'),
            value: s.fontSize,
            min: 14,
            max: 34,
            divisions: 10,
            onChanged: (v) => _update(s.copyWith(fontSize: v)),
          ),
          _SliderTile(
            title: _t('sheetOpacity'),
            subtitle: _t('sheetOpacityHint'),
            value: s.sheetOpacity * 100,
            min: 0,
            max: 90,
            divisions: 9,
            valueSuffix: '%',
            onChanged: (v) => _update(
              s.copyWith(sheetOpacity: (v / 100).clamp(0.0, 0.90)),
            ),
          ),
          SwitchListTile(
            title: Text(_t('mirrorTitle'), style: const TextStyle(fontSize: 15)),
            subtitle: Text(_t('mirrorHint'),
                style: const TextStyle(fontSize: 12, color: AppColors.homeTextSecondary)),
            activeTrackColor: AppColors.accent,
            activeThumbColor: Colors.white,
            inactiveThumbColor: Colors.white,
            trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
            inactiveTrackColor: const Color(0xFFC7C8CD),
            value: s.mirror,
            onChanged: (v) => _update(s.copyWith(mirror: v)),
          ),
          SwitchListTile(
            title: Text(_t('autoScroll'), style: const TextStyle(fontSize: 15)),
            subtitle: Text(_t('autoScrollHint'),
                style: const TextStyle(fontSize: 12, color: AppColors.homeTextSecondary)),
            activeTrackColor: AppColors.accent,
            activeThumbColor: Colors.white,
            inactiveThumbColor: Colors.white,
            trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
            inactiveTrackColor: const Color(0xFFC7C8CD),
            value: s.autoScroll,
            onChanged: (v) => _update(s.copyWith(autoScroll: v)),
          ),
          // 语言：12 个直接列出来当按钮，不用再点开。
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
            child: Text(_t('language'), style: const TextStyle(fontSize: 15)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: AppStrings.languageOptions.entries.map((entry) {
                final selected = s.language == entry.key;
                return GestureDetector(
                  onTap: () => _update(s.copyWith(language: entry.key)),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(
                      color: selected
                        ? AppColors.accent
                        : AppColors.lightControl,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: selected
                            ? AppColors.accent
                            : Colors.white70,
                      ),
                    ),
                    child: Text(
                      entry.key == AppStrings.systemCode ? _t('followSystem') : entry.value,
                      style: TextStyle(
                        fontSize: 13,
                        color: selected ? AppColors.homeText : AppColors.homeTextSecondary,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.normal,
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
          ]),
          SwitchListTile(
            title: Text(_t('defaultPrompt'), style: const TextStyle(fontSize: 15)),
            subtitle: Text(_t('defaultPromptHint'),
                style: const TextStyle(fontSize: 12, color: AppColors.homeTextSecondary)),
            activeTrackColor: AppColors.accent,
            activeThumbColor: Colors.white,
            inactiveThumbColor: Colors.white,
            trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
            inactiveTrackColor: const Color(0xFFC7C8CD),
            value: s.showDefaultPrompt,
            onChanged: _toggleDefaultPrompt,
          ),
        ].map((tile) => Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Material(
            shape: AppColors.cardShape,
            color: AppColors.homeCard,
            elevation: 3,
            shadowColor: const Color(0x26786A5A),
            clipBehavior: Clip.antiAlias,
            textStyle: const TextStyle(color: AppColors.homeText),
            child: ListTileTheme(textColor: AppColors.homeText, child: tile),
          ),
        )).toList(),
      ),
      ),
    );
  }
}

class _SliderTile extends StatelessWidget {
  final String title;
  final String subtitle;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final String valueSuffix;
  final ValueChanged<double> onChanged;

  const _SliderTile({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    this.valueSuffix = '',
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(title, style: const TextStyle(fontSize: 15)),
              ),
              Text('${value.round()}$valueSuffix',
                  style: const TextStyle(
                      fontSize: 14, color: AppColors.homeTextSecondary)),
            ],
          ),
          Text(subtitle,
              style: const TextStyle(fontSize: 12, color: AppColors.homeTextSecondary)),
          Slider(
            value: value,
            min: min,
            max: max,
            divisions: divisions,
            inactiveColor: Colors.black26,
            activeColor: AppColors.accent,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}
