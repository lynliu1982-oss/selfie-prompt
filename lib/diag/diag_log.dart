import 'package:flutter/foundation.dart';

import 'diag_file_sink.dart';

/// 轻量诊断日志：事件名 + 键值字段（错误码 / 文件名 / 时长），
/// iOS 上追加写入应用 Documents 目录下的 `diag.log`，总量超过 64KB 时截断滚动覆盖；
/// 网页预览不落盘，只走控制台。
///
/// 安全约定：只写事件名、错误码、路径文件名、时长等非隐私信息，
/// 不记录语音识别文本与提示词正文。同时照旧 `debugPrint` 到控制台。
class DiagLog {
  DiagLog._();

  static final DiagLog instance = DiagLog._();

  final DiagFileSink _sink = DiagFileSink();

  /// 记录一条诊断事件。[fields] 仅允许非隐私键值。
  Future<void> log(String event, [Map<String, Object?>? fields]) async {
    final time = DateTime.now().toIso8601String();
    final parts = <String>['event=$event'];
    fields?.forEach((key, value) {
      if (value != null) parts.add('$key=$value');
    });
    final line = '$time ${parts.join(' ')}\n';
    debugPrint('[diag] ${parts.join(' ')}');

    await _sink.append(line);
  }
}
