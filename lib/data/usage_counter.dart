import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 使用计数：字段即按钮，每行一设备一天。离线本地存，联网定时批量上传。
/// 后端接口未同步前 endpoint 为空，只本地累计不上传。
class UsageCounter {
  static const endpoint = 'https://voicebrain.duckdns.org/usage/teleprompter';
  static const _channel = MethodChannel('selfie_prompt/intro');
  static const fields = [
    'app_launch', 'free_trial', 'paywall_close', 'new_script', 'record',
    'record_to_edit', 'edit_page', 'edit_save', 'edit_delete', 'edit_import',
  ];
  static Timer? _timer;

  static String get _today {
    final n = DateTime.now();
    return '${n.year}-${n.month.toString().padLeft(2, '0')}-${n.day.toString().padLeft(2, '0')}';
  }

  static Future<void> bump(String field) async {
    if (!fields.contains(field)) return;
    final prefs = await SharedPreferences.getInstance();
    final key = 'usage.$_today.$field';
    await prefs.setInt(key, (prefs.getInt(key) ?? 0) + 1);
  }

  static void start() {
    unawaited(bump('app_launch'));
    _timer ??= Timer.periodic(const Duration(minutes: 5), (_) => unawaited(upload()));
    unawaited(upload());
  }

  static Future<void> upload() async {
    if (kIsWeb) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      // 合并原生侧计数（付费墙叉/试用/剪辑删除在 Swift 里记）
      final native = await _channel.invokeMapMethod<String, dynamic>('usageCounts');
      if (native != null) {
        for (final e in native.entries) {
          final key = 'usage.${e.key}';
          await prefs.setInt(key, (prefs.getInt(key) ?? 0) + (e.value as num).toInt());
        }
        await _channel.invokeMethod<void>('usageClear');
      }
      final deviceId = await _channel.invokeMethod<String>('deviceId') ?? '';
      final rows = <String, Map<String, int>>{};
      for (final key in prefs.getKeys().where((k) => k.startsWith('usage.'))) {
        final parts = key.split('.');
        if (parts.length != 3) continue;
        rows.putIfAbsent(parts[1], () => {})[parts[2]] = prefs.getInt(key) ?? 0;
      }
      if (rows.isEmpty) return;
      var batchId = prefs.getString('usage.batchId');
      if (batchId == null) {
        batchId = '${DateTime.now().microsecondsSinceEpoch}-${deviceId.hashCode}';
        await prefs.setString('usage.batchId', batchId);
      }
      final client = HttpClient();
      final req = await client.postUrl(Uri.parse(endpoint));
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode({
        'device_id': deviceId,
        'batch_id': batchId,
        'rows': [
          for (final e in rows.entries) {'date': e.key, 'counts': e.value},
        ],
      }));
      final resp = await req.close();
      await resp.drain<void>();
      client.close();
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        for (final key in prefs.getKeys().where((k) => k.startsWith('usage.')).toList()) {
          await prefs.remove(key);
        }
        await prefs.remove('usage.batchId');
      }
    } catch (_) {
      // 离线/失败保留本地，下轮补传
    }
  }
}
