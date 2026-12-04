import 'package:flutter/material.dart';

import '../app/app_theme.dart';
import 'recognition_inspector.dart';

/// 提词页「识别实时内容（验证用）」卡片：只展示识别事件流结果，不发起识别；
/// 正文逐句往上叠、最新在最上；高度由外层约束，内部滚动。
class InspectionCard extends StatelessWidget {
  final RecognitionInspector inspector;

  const InspectionCard({super.key, required this.inspector});

  @override
  Widget build(BuildContext context) {
    final reversed = inspector.partialTexts.reversed.toList();
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '识别实时内容（验证用）',
            style: TextStyle(color: Colors.white70, fontSize: 14, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: reversed.isEmpty
                ? const Align(
                    alignment: Alignment.topLeft,
                    child: Text('暂未识别到内容', style: TextStyle(color: Colors.white54, fontSize: 19)),
                  )
                : SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final text in reversed)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: Text(
                              text,
                              style: const TextStyle(color: Colors.white, fontSize: 19, height: 1.3),
                            ),
                          ),
                      ],
                    ),
                  ),
          ),
          const SizedBox(height: 8),
          Text(
            '${inspector.statusLabel} · 音频块 ${inspector.taps} · 结果 ${inspector.partialCount} 次 · '
            '错误码：${inspector.lastErrorCode ?? '无'}',
            style: const TextStyle(color: Colors.white60, fontSize: 12),
          ),
          if (inspector.outcomeTitle != null) ...[
            const SizedBox(height: 6),
            Text(
              inspector.outcomeTitle!,
              style: const TextStyle(color: AppColors.accent, fontSize: 13),
            ),
            Text(
              inspector.outcomeDetail,
              style: const TextStyle(color: Colors.white54, fontSize: 11),
            ),
          ],
        ],
      ),
    );
  }
}
