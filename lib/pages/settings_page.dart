import 'package:flutter/material.dart';

import '../app/app_theme.dart';
import '../capture/native_capture.dart';
import '../data/prompt_library.dart';

/// 设置页：显示参数、权限说明、数据维护。
class SettingsPage extends StatefulWidget {
  final PromptLibrary library;

  const SettingsPage({super.key, required this.library});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  PromptLibrary get _library => widget.library;
  final _capture = NativeCaptureService();
  String _speechLanguage = '跟随系统';

  @override
  void initState() {
    super.initState();
    _loadSpeechLanguage();
  }

  Future<void> _loadSpeechLanguage() async {
    try {
      final data = await _capture.getSpeechLanguages();
      final names = _languageNames(data);
      if (mounted) {
        setState(() => _speechLanguage = names[data['selected']] ?? '跟随系统');
      }
    } on NativeCaptureException {
      // The original settings remain usable when native speech is unavailable.
    }
  }

  Map<String, String> _languageNames(Map<dynamic, dynamic> data) => {
    '': '跟随系统',
    for (final entry
        in (data['languages'] as List? ?? const []).whereType<Map>())
      entry['id'] as String: entry['name'] as String,
  };

  Future<void> _chooseSpeechLanguage() async {
    try {
      final data = await _capture.getSpeechLanguages();
      if (!mounted) return;
      final names = _languageNames(data);
      if (names.length == 1) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('这台设备不支持选择端侧语音转写模型')));
        return;
      }
      final selected = await showDialog<String>(
        context: context,
        builder: (context) => SimpleDialog(
          title: const Text('语音识别语言'),
          children: [
            for (final entry in names.entries)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, entry.key),
                child: Row(
                  children: [
                    Expanded(child: Text(entry.value)),
                    if (entry.key == data['selected']) const Icon(Icons.check),
                  ],
                ),
              ),
          ],
        ),
      );
      if (selected == null || !mounted) return;
      await _capture.setSpeechLanguage(selected);
      if (mounted) setState(() => _speechLanguage = names[selected]!);
    } on NativeCaptureException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.message)));
      }
    }
  }

  Future<void> _update(AppSettings next) async {
    await _library.updateSettings(next);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final s = _library.settings;

    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          const _SectionHeader('显示'),
          _SliderTile(
            title: '字号',
            subtitle: '提词浮层里文字的大小',
            value: s.fontSize,
            min: 14,
            max: 26,
            divisions: 6,
            onChanged: (v) => _update(s.copyWith(fontSize: v)),
          ),
          SwitchListTile(
            title: const Text('前置镜头镜像', style: TextStyle(fontSize: 15)),
            subtitle: const Text(
              '预览左右翻转，和照镜子一致',
              style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
            ),
            activeTrackColor: AppColors.accent,
            value: s.mirror,
            onChanged: (v) => _update(s.copyWith(mirror: v)),
          ),
          SwitchListTile(
            title: const Text('自动滚动', style: TextStyle(fontSize: 15)),
            subtitle: const Text(
              '朗读时文字跟随当前句上下滚动',
              style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
            ),
            activeTrackColor: AppColors.accent,
            value: s.autoScroll,
            onChanged: (v) => _update(s.copyWith(autoScroll: v)),
          ),

          const _SectionHeader('语音识别'),
          ListTile(
            title: const Text('识别语言', style: TextStyle(fontSize: 15)),
            subtitle: Text(_speechLanguage),
            trailing: const Icon(Icons.chevron_right),
            onTap: _chooseSpeechLanguage,
          ),

          const _SectionHeader('提示词库'),
          ListTile(
            title: const Text('提示词数量', style: TextStyle(fontSize: 15)),
            trailing: Text(
              '${_library.items.length} 条',
              style: const TextStyle(color: AppColors.textSecondary),
            ),
          ),
          ListTile(
            title: const Text('恢复示例提示词', style: TextStyle(fontSize: 15)),
            subtitle: const Text('重新加入内置的「自我介绍」示例',
                style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
            onTap: () async {
              await _library.restoreSample();
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('示例提示词已加入')),
                );
              }
            },
          ),

          const _SectionHeader('权限'),
          const ListTile(
            leading: Icon(Icons.videocam_outlined),
            title: Text('相机', style: TextStyle(fontSize: 15)),
            subtitle: Text('用于自拍预览。若已拒绝，请到 系统设置 › 隐私与安全 › 相机 打开。',
                style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
          ),
          const ListTile(
            leading: Icon(Icons.mic_none),
            title: Text('麦克风与语音识别', style: TextStyle(fontSize: 15)),
            subtitle: Text('用于识别朗读进度。若已拒绝，请到 系统设置 › 隐私与安全 › 麦克风 / 语音识别 打开。',
                style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
          ),

          const _SectionHeader('关于'),
          const ListTile(
            leading: Icon(Icons.info_outline),
            title: Text('版本', style: TextStyle(fontSize: 15)),
            trailing: Text(
              String.fromEnvironment('APP_BUILD_LABEL', defaultValue: '开发版本'),
              style: TextStyle(color: AppColors.textSecondary),
            ),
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
