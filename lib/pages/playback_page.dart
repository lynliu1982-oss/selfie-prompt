import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app/app_theme.dart';
import '../i18n/app_strings.dart';

/// 回放页结果：放弃（删掉）或存储。
enum PlaybackDecision { discard, store }

/// 录完回放页：视频/录音从头自动播放，画面下左放弃、右存储。
///
/// 点画面暂停/继续，播完点画面从头再播。返回 [PlaybackDecision]，
/// 实际删文件 / 存相册由提词页执行。
class PlaybackPage extends StatefulWidget {
  final String path;
  final bool isAudio;
  final double durationSeconds;
  final String lang;

  const PlaybackPage({
    super.key,
    required this.path,
    required this.isAudio,
    required this.durationSeconds,
    required this.lang,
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
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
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
                        decoration: const BoxDecoration(
                          color: Color(0x73000000),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          _ended ? Icons.replay : Icons.play_arrow,
                          color: Colors.white,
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
                      onTap: _togglePlay,
                      child: const ColoredBox(color: Colors.transparent),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 26),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () =>
                          Navigator.of(context).pop(PlaybackDecision.discard),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 15),
                        side: const BorderSide(color: Color(0x59FFFFFF)),
                        backgroundColor: const Color(0x14FFFFFF),
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                        textStyle: const TextStyle(fontSize: 17),
                      ),
                      child: Text(_t('discard')),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: FilledButton(
                      onPressed: () =>
                          Navigator.of(context).pop(PlaybackDecision.store),
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 15),
                        backgroundColor: AppColors.accent,
                        foregroundColor: const Color(0xFF1A1200),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                        textStyle: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      child: Text(_t('store')),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
