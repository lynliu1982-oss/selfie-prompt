import 'dart:async';

import 'package:flutter/material.dart';

import '../capture/native_capture.dart';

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

class _EditorPageState extends State<EditorPage> with WidgetsBindingObserver {
  final _capture = NativeCaptureService();
  StreamSubscription<CaptureEvent>? _dictation;
  bool _listening = false;
  bool _starting = false;
  Timer? _finishTimeout;
  int _dictationGeneration = 0;
  String _dictationPrefix = '';
  late final TextEditingController _title;
  late final TextEditingController _body;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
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
    WidgetsBinding.instance.removeObserver(this);
    _endDictation();
    _title.dispose();
    _body.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      if (_starting || _listening) setState(_endDictation);
    }
  }

  Future<void> _toggleDictation() async {
    if (_finishTimeout != null) return;
    if (_starting) {
      setState(_endDictation);
      return;
    }
    if (_listening) {
      setState(() {
        _finishTimeout = Timer(const Duration(seconds: 3), () {
          if (mounted) setState(_endDictation);
        });
      });
      try {
        await _capture.finishDictation();
      } on NativeCaptureException catch (error) {
        if (mounted && _finishTimeout != null) {
          _showDictationError(error.message);
        }
      }
      return;
    }
    FocusScope.of(context).unfocus();
    final generation = ++_dictationGeneration;
    _dictationPrefix = _body.text;
    setState(() => _starting = true);
    _dictation = _capture.events().listen(
      (event) {
        if (!mounted || generation != _dictationGeneration) return;
        switch (event) {
          case RecognitionEvent(:final text, :final isFinal):
            if (text.trim().isNotEmpty) {
              final separator =
                  _dictationPrefix.isEmpty || _dictationPrefix.endsWith('\n')
                  ? ''
                  : '\n';
              final body = '$_dictationPrefix$separator${text.trimLeft()}';
              _body.value = TextEditingValue(
                text: body,
                selection: TextSelection.collapsed(offset: body.length),
              );
            }
            if (isFinal) setState(_endDictation);
          case CaptureErrorEvent(:final message):
            _showDictationError(message);
          default:
            break;
        }
      },
      onError: (Object error) {
        if (mounted && generation == _dictationGeneration) {
          _showDictationError('语音输入连接中断，请重试');
        }
      },
    );
    try {
      await _capture.startDictation();
      if (!mounted || generation != _dictationGeneration) return;
      setState(() {
        _starting = false;
        _listening = true;
      });
    } on NativeCaptureException catch (error) {
      if (mounted && generation == _dictationGeneration) {
        _showDictationError(error.message);
      }
    }
  }

  void _showDictationError(String message) {
    setState(_endDictation);
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  void _endDictation() {
    if (!_starting && !_listening) return;
    ++_dictationGeneration;
    _finishTimeout?.cancel();
    _finishTimeout = null;
    _starting = false;
    _listening = false;
    unawaited(_dictation?.cancel());
    _dictation = null;
    unawaited(_capture.stopRecognition().catchError((Object _) {}));
  }

  bool get _canSave => _finishTimeout == null && _body.text.trim().isNotEmpty;

  String get _effectiveTitle {
    final t = _title.text.trim();
    if (t.isNotEmpty) return t;
    final firstLine = _body.text
        .trim()
        .split(RegExp(r'[\n。！？!?]'))
        .first
        .trim();
    if (firstLine.isEmpty) return '未命名提示词';
    return firstLine.length > 12 ? firstLine.substring(0, 12) : firstLine;
  }

  void _save() {
    if (!_canSave) return;
    _endDictation();
    final id =
        widget.item?.id ?? DateTime.now().microsecondsSinceEpoch.toString();
    Navigator.of(
      context,
    ).pop(PromptItem(id: id, title: _effectiveTitle, text: _body.text.trim(), tags: widget.item?.tags ?? const []));
  }

  @override
  Widget build(BuildContext context) {
    final body = _body.text;
    final cjk = RegExp(r'[\u3400-\u9FFF\u3040-\u30FF\uAC00-\uD7AF]');
    final characters = cjk.allMatches(body).length;
    final words = RegExp(r'\w+', unicode: true).allMatches(body.replaceAll(cjk, ' ')).length;
    final seconds = (characters / 4 + words / 2.5).ceil();
    final duration = seconds < 60 ? '$seconds 秒' : '${seconds ~/ 60} 分 ${seconds % 60} 秒';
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
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                ),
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
                  readOnly: _starting || _listening,
                  maxLines: null,
                  expands: true,
                  textAlignVertical: TextAlignVertical.top,
                  keyboardType: TextInputType.multiline,
                  style: const TextStyle(fontSize: 16, height: 1.7),
                  decoration: const InputDecoration(
                    hintText: '把要念的内容贴进来。句号、问号、感叹号或换行会分成一句一句。',
                    hintStyle: TextStyle(
                      fontSize: 14,
                      color: Colors.white30,
                      height: 1.6,
                    ),
                    border: InputBorder.none,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Text(
                    '预估时长 $duration\n共 ${_body.text.trim().isEmpty ? 0 : (count == 0 ? 1 : count)} 句 · ${_body.text.trim().length} 字',
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const Spacer(),
                  if (_body.text.isNotEmpty && !_starting && !_listening)
                    TextButton(
                      onPressed: () => _body.clear(),
                      child: const Text(
                        '清空',
                        style: TextStyle(
                          fontSize: 12,
                          color: AppColors.textTertiary,
                        ),
                      ),
                    ),
                  IconButton.filled(
                    style: IconButton.styleFrom(
                      fixedSize: const Size(58, 58),
                      backgroundColor: AppColors.accent,
                      foregroundColor: Colors.white,
                    ),
                    iconSize: 31,
                    tooltip: _starting || _listening ? '停止语音输入' : '语音输入',
                    onPressed: _finishTimeout == null ? _toggleDictation : null,
                    icon: Icon(
                      _listening ? Icons.stop_circle_outlined : Icons.mic_none,
                    ),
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
