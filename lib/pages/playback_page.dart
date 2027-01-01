import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app/app_theme.dart';
import '../data/prompt_library.dart';
import '../i18n/app_strings.dart';

import '../data/usage_counter.dart';
import 'clip_editor.dart';
import 'saved_page.dart';

enum PlaybackDecision { discard, store }

class PlaybackPage extends StatefulWidget {
  final String path;
  final bool isAudio;
  final double durationSeconds;
  final String lang;
  final String languageSetting;
  final int sizeBytes;
  final String title;
  final PromptLibrary? library;

  const PlaybackPage({
    super.key,
    required this.path,
    required this.isAudio,
    required this.durationSeconds,
    required this.lang,
    this.languageSetting = 'system',
    this.sizeBytes = 0,
    this.title = '',
    this.library,
  });

  @override
  State<PlaybackPage> createState() => _PlaybackPageState();
}

class _PlaybackPageState extends State<PlaybackPage> {
  MethodChannel? _channel;
  Timer? _webTimer;
  double _position = 0;
  late double _duration = widget.durationSeconds;
  bool _playing = true;
  bool _ended = false;
  bool _busy = false;
  bool _saved = false;

  Future<void> _handleAction(bool edit) async {
    if (_busy || (!edit && _saved)) return;
    if (_playing) _togglePlay();
    setState(() => _busy = true);
    try {
      if (edit) {
        final kind = await ClipEditor.open(context,widget.languageSetting,path:widget.path,title:widget.title);
        if (!mounted) return;
        // 剪辑完点「存储」：直接跳到已保存的视频/音频，不停在原视频页。
        if (kind != null) { setState(() => _saved = true); _goSaved(kind); return; }
      } else {
        final warning = await ClipEditor.save(
          path: widget.path, audio: widget.isAudio, duration: widget.durationSeconds,
          bytes: widget.sizeBytes, title: widget.title, lang: widget.lang,
        );
        if (!mounted) return;
        // 录完第一步「存储」只存不跳，留在本页还能去剪辑；
        // 剪辑完的「存储」才跳已保存文件夹（上面 edit 分支）。
        setState(() => _saved = true);
        if (warning != null) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(warning)));
      }
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$error')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _goSaved(String kind) {
    final library = widget.library;
    if (library == null) return;
    Navigator.of(context).pushReplacement(MaterialPageRoute(
      builder: (_) => SavedFolderPage(kind: kind, library: library),
    ));
  }

  Widget _button(String key, bool primary, VoidCallback? tap) => Expanded(
    child: GlassAction(primary: primary, enabled: !_busy && tap != null, overMedia: true,
      child: FilledButton(
      onPressed: _busy ? null : tap,
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(vertical: 15,horizontal: 8),
        backgroundColor: Colors.transparent,
        foregroundColor: AppColors.homeText,
        disabledBackgroundColor: Colors.transparent, disabledForegroundColor: AppColors.homeTextTertiary,
        shape: const StadiumBorder(), textStyle: const TextStyle(fontSize: 17,fontWeight: FontWeight.w600),
      ),
      child: FittedBox(fit: BoxFit.scaleDown,child: Text(_t(key),maxLines: 1)),
    )),
  );

  String _t(String key) => AppStrings.text(widget.lang, key);

  @override
  void initState() {
    super.initState();
    if (kIsWeb) {
      // 网页预览没有原生播放器：模拟进度，布局和按钮照常可点。
      _webTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
        if (!_playing || _ended) return;
        setState(() {
          _position += 0.25;
          if (_position >= _duration) {
            _position = _duration;
            _ended = true;
            _playing = false;
          }
        });
      });
    }
  }

  @override
  void dispose() {
    _webTimer?.cancel();
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  void _onPlatformViewCreated(int viewId) {
    _channel = MethodChannel('selfie_prompt/playback/$viewId');
    _channel!.setMethodCallHandler((call) async {
      if (call.method != 'onProgress' || !mounted) return;
      final args = call.arguments as Map;
      setState(() {
        _position = (args['position'] as num).toDouble();
        final duration = (args['duration'] as num).toDouble();
        if (duration > 0) _duration = duration;
        if (args['ended'] == true) {
          _ended = true;
          _playing = false;
        }
      });
    });
  }

  void _togglePlay() {
    if (_ended) {
      setState(() {
        _ended = false;
        _playing = true;
        _position = 0;
      });
      _channel?.invokeMethod('restart');
      return;
    }
    setState(() => _playing = !_playing);
    _channel?.invokeMethod(_playing ? 'play' : 'pause');
  }

  String _fmt(double seconds) {
    final s = seconds.floor();
    final m = s ~/ 60;
    final r = s % 60;
    return '${m.toString().padLeft(2, '0')}:${r.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final progress = _duration <= 0
        ? 0.0
        : (_position / _duration).clamp(0.0, 1.0);
    return PopScope<PlaybackDecision>(
      canPop: !_busy && _saved,
      child: Scaffold(
      backgroundColor: Colors.black,
      body: GradientBackground(child: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (kIsWeb)
                    Container(
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [
                            Color(0xFF3A4A5A),
                            Color(0xFF1C2733),
                            Color(0xFF0D141C),
                          ],
                        ),
                      ),
                    )
                  else
                    UiKitView(
                      viewType: 'selfie_prompt/playback',
                      creationParams: {'path': widget.path},
                      creationParamsCodec: const StandardMessageCodec(),
                      onPlatformViewCreated: _onPlatformViewCreated,
                    ),
                  if (widget.isAudio)
                    const Center(
                      child: Icon(
                        Icons.graphic_eq,
                        color: Colors.white54,
                        size: 72,
                      ),
                    ),
                  Positioned(
                    top: 14,
                    left: 16,
                    child: Text(
                      _t('playback'),
                      style: const TextStyle(
                        color: Color(0xD9FFFFFF),
                        fontSize: 13,
                      ),
                    ),
                  ),
                  Positioned(
                    top: 14,
                    right: 16,
                    child: Text(
                      '${_fmt(_position)} / ${_fmt(_duration)}',
                      style: const TextStyle(
                        color: Color(0xD9FFFFFF),
                        fontSize: 13,
                      ),
                    ),
                  ),
                  if (!_playing)
                    Center(
                      child: Container(
                        width: 64,
                        height: 64,
                        decoration: AppGlass.mediaCircle,
                        child: Icon(
                          _ended ? Icons.replay : Icons.play_arrow,
                          color: AppColors.homeText,
                          size: 36,
                        ),
                      ),
                    ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: LinearProgressIndicator(
                      value: progress,
                      minHeight: 3,
                      backgroundColor: const Color(0x40FFFFFF),
                      valueColor: const AlwaysStoppedAnimation(
                        AppColors.accent,
                      ),
                    ),
                  ),
                  // 透明点击层盖在原生播放画面上，保证点画面能暂停/继续
                  // （PlatformView 会吃掉触摸，祖先手势收不到）。
                  Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _busy ? null : _togglePlay,
                      child: const ColoredBox(color: Colors.transparent),
                    ),
                  ),
                  if (_saved)
                    PositionedDirectional(top: 8,start: 8,child: DecoratedBox(decoration: AppGlass.mediaCircle, child: IconButton(
                      color: AppColors.homeText,
                      onPressed: _busy ? null : () => Navigator.pop(context,PlaybackDecision.store),
                      icon: const Icon(Icons.arrow_back),
                    ))),
                ],
              ),
            ),
            if (_busy) const LinearProgressIndicator(color: AppColors.accent),
            Padding(
              padding: const EdgeInsets.fromLTRB(16,18,16,26),
              child: Row(children: [
                if (!_saved) ...[
                  _button('discard',false,() => Navigator.pop(context,PlaybackDecision.discard)),
                  const SizedBox(width: 8),
                ],
                _button('goEdit',_saved,() { UsageCounter.bump('record_to_edit'); _handleAction(true); }),
                const SizedBox(width: 8),
                _button(_saved ? 'savedTab' : 'store',!_saved,_saved ? null : () => _handleAction(false)),
              ]),
            ),
          ],
        ),
      ),
    )));
  }
}
