import 'package:flutter/material.dart';

import '../app/app_theme.dart';
import '../data/prompt_library.dart';
import '../i18n/app_strings.dart';

/// 设置页：显示参数、权限说明、数据维护。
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

  /// 语言列表是否展开。
  bool _languageOpen = false;

  Future<void> _update(AppSettings next) async {
    await _library.updateSettings(next);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final s = _library.settings;

    return Scaffold(
      appBar: AppBar(title: Text(_t('settings'))),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          _SectionHeader(_t('displaySection')),
          _SliderTile(
            title: _t('fontSize'),
            subtitle: _t('fontSizeHint'),
            value: s.fontSize,
            min: 14,
            max: 34,
            divisions: 10,
            onChanged: (v) => _update(s.copyWith(fontSize: v)),
          ),
          SwitchListTile(
            title: Text(_t('mirrorTitle'), style: const TextStyle(fontSize: 15)),
            subtitle: Text(_t('mirrorHint'),
                style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
            activeTrackColor: AppColors.accent,
            value: s.mirror,
            onChanged: (v) => _update(s.copyWith(mirror: v)),
          ),
          SwitchListTile(
            title: Text(_t('autoScroll'), style: const TextStyle(fontSize: 15)),
            subtitle: Text(_t('autoScrollHint'),
                style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
            activeTrackColor: AppColors.accent,
            value: s.autoScroll,
            onChanged: (v) => _update(s.copyWith(autoScroll: v)),
          ),
          // 语言：全 App 系统级语言（界面文案与识别语种都跟它走）。
          ListTile(
            title: Text(_t('language'), style: const TextStyle(fontSize: 15)),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  s.language == AppStrings.systemCode
                      ? _t('followSystem')
                      : AppStrings.languageOptions[s.language] ?? s.language,
                  style: const TextStyle(color: AppColors.textSecondary),
                ),
                Icon(
                  _languageOpen
                      ? Icons.keyboard_arrow_up
                      : Icons.keyboard_arrow_down,
                  color: AppColors.textSecondary,
                ),
              ],
            ),
            onTap: () => setState(() => _languageOpen = !_languageOpen),
          ),
          if (_languageOpen)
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
                            ? AppColors.accent.withValues(alpha: 0.18)
                            : AppColors.surface,
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(
                          color: selected
                              ? AppColors.accent
                              : Colors.white.withValues(alpha: 0.12),
                        ),
                      ),
                      child: Text(
                        entry.value,
                        style: TextStyle(
                          fontSize: 13,
                          color: selected ? AppColors.accent : Colors.white,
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

          _SectionHeader(_t('librarySection')),
          ListTile(
            title: Text(_t('promptCount'), style: const TextStyle(fontSize: 15)),
            trailing: Text(
              _t('promptCountValue', {'n': _library.items.length.toString()}),
              style: const TextStyle(color: AppColors.textSecondary),
            ),
          ),
          ListTile(
            title: Text(_t('restoreSample'), style: const TextStyle(fontSize: 15)),
            subtitle: Text(_t('restoreSampleHint'),
                style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
            onTap: () async {
              await _library.restoreSample();
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(_t('sampleRestored'))),
                );
              }
            },
          ),

          _SectionHeader(_t('permissionsSection')),
          ListTile(
            leading: const Icon(Icons.videocam_outlined),
            title: Text(_t('cameraPerm'), style: const TextStyle(fontSize: 15)),
            subtitle: Text(_t('cameraPermHint'),
                style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
          ),
          ListTile(
            leading: const Icon(Icons.mic_none),
            title: Text(_t('micPerm'), style: const TextStyle(fontSize: 15)),
            subtitle: Text(_t('micPermHint'),
                style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
          ),

          _SectionHeader(_t('aboutSection')),
          ListTile(
            leading: const Icon(Icons.info_outline),
            title: Text(_t('version'), style: const TextStyle(fontSize: 15)),
            trailing: const Text('1.0.0', style: TextStyle(color: AppColors.textSecondary)),
          ),
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String title;

  const _SectionHeader(this.title);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 8),
      child: Text(
        title,
        style: const TextStyle(
          fontSize: 12,
          color: AppColors.textTertiary,
          letterSpacing: 1.2,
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
  final ValueChanged<double> onChanged;

  const _SliderTile({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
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
              Text('${value.round()}',
                  style: const TextStyle(
                      fontSize: 14, color: AppColors.textSecondary)),
            ],
          ),
          Text(subtitle,
              style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
          Slider(
            value: value,
            min: min,
            max: max,
            divisions: divisions,
            activeColor: AppColors.accent,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}
