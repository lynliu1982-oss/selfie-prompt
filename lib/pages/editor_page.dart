import 'package:flutter/material.dart';

import '../app/app_theme.dart';
import '../data/prompt_library.dart';
import '../data/prompt_stats.dart';
import '../i18n/app_strings.dart';

/// 新建 / 编辑提示词。
class EditorPage extends StatefulWidget {
  final PromptLibrary library;
  final PromptItem? item;

  const EditorPage({super.key, required this.library, this.item});

  @override
  State<EditorPage> createState() => _EditorPageState();
}

class _EditorPageState extends State<EditorPage> {
  late final TextEditingController _title;
  late final TextEditingController _body;

  @override
  void initState() {
    super.initState();
    _title = TextEditingController(text: widget.item?.title ?? '');
    _body = TextEditingController(text: widget.item?.text ?? '');
    _body.addListener(_onChanged);
    _title.addListener(_onChanged);
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _title.dispose();
    _body.dispose();
    super.dispose();
  }

  /// 当前界面文案语言（跟随 App 语言设置）。
  String get _lang => AppStrings.resolve(widget.library.settings.language);

  String _t(String key, [Map<String, String>? params]) =>
      AppStrings.text(_lang, key, params);

  bool get _canSave => _body.text.trim().isNotEmpty;

  String get _effectiveTitle {
    final t = _title.text.trim();
    if (t.isNotEmpty) return t;
    final firstLine =
        _body.text.trim().split(RegExp(r'[\n。！？!?؟.]')).first.trim();
    if (firstLine.isEmpty) return _t('untitledPrompt');
    return firstLine.length > 12 ? firstLine.substring(0, 12) : firstLine;
  }

  void _save() {
    if (!_canSave) return;
    final id = widget.item?.id ??
        DateTime.now().microsecondsSinceEpoch.toString();
    Navigator.of(context).pop(
      PromptItem(id: id, title: _effectiveTitle, text: _body.text.trim()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final stats = PromptStats.measure(_body.text, _lang);

    return Scaffold(
      extendBodyBehindAppBar: true,
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        leading: const GlassBack(),
        backgroundColor: Colors.transparent,
        iconTheme: const IconThemeData(color: AppColors.homeText),
        titleTextStyle: const TextStyle(color: AppColors.homeText, fontSize: 18, fontWeight: FontWeight.w600),
        title: Text(widget.item == null ? _t('newPrompt') : _t('editPromptTitle')),
        actions: [
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 12),
            child: Center(child: GlassAction(primary: true, enabled: _canSave,
              child: FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.transparent,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              disabledBackgroundColor: Colors.transparent),
            onPressed: _canSave ? _save : null,
            child: Text(
              _t('save'),
              style: TextStyle(
                color: _canSave ? AppColors.homeText : AppColors.homeTextTertiary,
                fontWeight: FontWeight.w600,
              ),
            ),
          )))),
        ],
      ),
      body: GradientBackground(child: SafeArea(top: false,
        child: Container(
          decoration: AppGlass.card(),
          margin: const EdgeInsets.fromLTRB(12, 128, 12, 12),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _title,
                textInputAction: TextInputAction.next,
                style: const TextStyle(color: AppColors.homeText, fontSize: 20, fontWeight: FontWeight.w600),
                decoration: InputDecoration(
                  hintText: _t('titleHint'),
                  hintStyle: const TextStyle(fontSize: 18, color: AppColors.homeTextTertiary),
                  border: InputBorder.none,
                ),
              ),
              const Divider(height: 20, color: Colors.black12),
              Expanded(
                child: TextField(
                  controller: _body,
                  maxLines: null,
                  expands: true,
                  textAlignVertical: TextAlignVertical.top,
                  keyboardType: TextInputType.multiline,
                  style: const TextStyle(color: AppColors.homeText, fontSize: 16, height: 1.7),
                  decoration: InputDecoration(
                    hintText: _t('bodyHint'),
                    hintStyle: const TextStyle(fontSize: 14, color: AppColors.homeTextTertiary, height: 1.6),
                    border: InputBorder.none,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      stats.label(_lang),
                      style: const TextStyle(
                          fontSize: 12, color: AppColors.homeTextSecondary),
                    ),
                  ),
                  if (_body.text.isNotEmpty)
                    TextButton(
                      onPressed: () => _body.clear(),
                      child: Text(_t('clear'),
                          style: const TextStyle(
                              fontSize: 12, color: AppColors.homeTextSecondary)),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
      ),
    );
  }
}
