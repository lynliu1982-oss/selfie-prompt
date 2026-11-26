import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 轻量诊断日志：事件名 + 键值字段（错误码 / 文件名 / 时长），
/// 追加写入应用 Documents 目录下的 `diag.log`，总量超过 64KB 时截断滚动覆盖。
///
/// 安全约定：只写事件名、错误码、路径文件名、时长等非隐私信息，
/// 不记录语音识别文本与提示词正文。同时照旧 `debugPrint` 到控制台。
class DiagLog {
  DiagLog._();

  static final DiagLog instance = DiagLog._();

  static const MethodChannel _channel = MethodChannel('selfie_prompt/capture');
  static const int _maxBytes = 64 * 1024;

  File? _file;
  Future<void>? _fileResolution;

  Future<void> _ensureFile() => _fileResolution ??= _resolveFile();

  Future<void> _resolveFile() async {
    try {
      final dir = await _channel.invokeMethod<String>('getDocumentsDir');
      if (dir != null && dir.isNotEmpty) {
        _file = File('$dir${Platform.pathSeparator}diag.log');
      }
    } catch (_) {
      // 无原生通道（如 Windows / 单元测试环境）：仅保留控制台输出。
    }
  }

  /// 记录一条诊断事件。[fields] 仅允许非隐私键值。
  Future<void> log(String event, [Map<String, Object?>? fields]) async {
    final time = DateTime.now().toIso8601String();
    final parts = <String>['event=$event'];
    fields?.forEach((key, value) {
      if (value != null) parts.add('$key=$value');
    });
    final line = '$time ${parts.join(' ')}\n';
    debugPrint('[diag] ${parts.join(' ')}');

    try {
      await _ensureFile();
      final file = _file;
      if (file == null) return;
      if (await file.exists() && await file.length() > _maxBytes) {
        await file.writeAsString('', flush: true);
      }
      await file.writeAsString(line, mode: FileMode.append, flush: true);
    } catch (_) {
      // 写日志失败不影响业务流程。
    }
  }
}
