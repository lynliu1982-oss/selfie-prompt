import 'dart:io';

import 'package:flutter/services.dart';

/// 诊断日志落盘（iOS / 桌面）：写应用 Documents 目录下的 `diag.log`，
/// 总量超过 64KB 时截断滚动覆盖。只写事件名、错误码等非隐私信息。
class DiagFileSink {
  static const MethodChannel _channel =
      MethodChannel('selfie_prompt/capture');
  static const int _maxBytes = 64 * 1024;

  File? _file;
  bool _resolved = false;

  Future<void> _ensureFile() async {
    if (_resolved) return;
    _resolved = true;
    try {
      final dir = await _channel.invokeMethod<String>('getDocumentsDir');
      if (dir != null && dir.isNotEmpty) {
        _file = File('$dir${Platform.pathSeparator}diag.log');
      }
    } catch (_) {
      // 无原生通道（如单元测试环境）：仅保留控制台输出。
    }
  }

  Future<void> append(String line) async {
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
