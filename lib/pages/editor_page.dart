import 'package:flutter/material.dart';

import '../app/app_theme.dart';
import '../data/prompt_library.dart';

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

  bool get _canSave => _body.text.trim().isNotEmpty;

  String get _effectiveTitle {
    final t = _title.text.trim();
    if (t.isNotEmpty) return t;
    final firstLine = _body.text.trim().split(RegExp(r'[\n。！？!?]')).first.trim();
    if (firstLine.isEmpty) return '未命名提示词';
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
    final count = RegExp(r'[。！？!?\n；;]').allMatches(_body.text).length;

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.item == null ? '新建提示词' : '编辑提示词'),
        actions: [
          TextButton(
            onPressed: _canSave ? _save : null,
            child: Text(
              '保存',
              style: TextStyle(
                color: _canSave ? AppColors.accent : AppColors.textTertiary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _title,
                textInputAction: TextInputAction.next,
                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
                decoration: const InputDecoration(
                  hintText: '标题（可留空，自动取首句）',
                  hintStyle: TextStyle(fontSize: 18, color: Colors.white30),
                  border: InputBorder.none,
                ),
              ),
              const Divider(height: 20),
              Expanded(
                child: TextField(
                  controller: _body,
                  maxLines: null,
                  expands: true,
                  textAlignVertical: TextAlignVertical.top,
                  keyboardType: TextInputType.multiline,
                  style: const TextStyle(fontSize: 16, height: 1.7),
                  decoration: const InputDecoration(
                    hintText: '把要念的内容贴进来。句号、问号、感叹号或换行会分成一句一句。',
                    hintStyle: TextStyle(fontSize: 14, color: Colors.white30, height: 1.6),
                    border: InputBorder.none,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Text(
                    '共 ${_body.text.trim().isEmpty ? 0 : (count == 0 ? 1 : count)} 句 · ${_body.text.trim().length} 字',
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.textSecondary),
                  ),
                  const Spacer(),
                  if (_body.text.isNotEmpty)
                    TextButton(
                      onPressed: () => _body.clear(),
                      child: const Text('清空',
                          style: TextStyle(
                              fontSize: 12, color: AppColors.textTertiary)),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
