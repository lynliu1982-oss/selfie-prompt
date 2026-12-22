// Flutter adaptation of app-review-kit/review-kit.js. All state is scoped
// to the iOS app. Stars are decorative, not a rating selector.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app/app_theme.dart';
import '../i18n/app_strings.dart';

class ReviewCard extends StatefulWidget {
  const ReviewCard({super.key, required this.lang});
  final String lang;

  @override
  State<ReviewCard> createState() => _ReviewCardState();
}

class _ReviewCardState extends State<ReviewCard> {
  static const channel = MethodChannel('selfie_prompt/review');
  bool visible = false;
  bool busy = false;
  bool failed = false;
  String t(String key) => AppStrings.text(widget.lang, key);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final show = await channel.invokeMethod<bool>('status');
      if (mounted && show == true) setState(() => visible = true);
    } on MissingPluginException {
      // No StoreKit on the web preview.
    } on PlatformException {
      // Leave the list usable if StoreKit is unavailable.
    }
  }

  Future<void> _close() async {
    setState(() => visible = false);
    try {
      await channel.invokeMethod<void>('dismiss');
    } on PlatformException {
      // The card is already closed in this view.
    } on MissingPluginException {
      return;
    }
  }

  Future<void> _rate() async {
    if (busy) return;
    setState(() { busy = true; failed = false; });
    var opened = false;
    try {
      opened = await channel.invokeMethod<bool>('openReview') == true;
    } on PlatformException {
      opened = false;
    } on MissingPluginException {
      opened = false;
    }
    if (mounted) setState(() {
      busy = false;
      failed = !opened;
      if (opened) visible = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!visible) return const SizedBox.shrink();
    const ink = AppColors.homeText;
    return Container(
      key: const ValueKey('review-card'),
      margin: const EdgeInsets.fromLTRB(16,4,16,6),
      decoration: BoxDecoration(
        gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
          colors: [Color(0xFFFFF3C8),Color(0xFFFFE499),Color(0xFFFFEDB6)]),
        border: Border.all(color: const Color(0x88FFFFFF), width: .8),
        boxShadow: const [
          BoxShadow(color: Color(0x547B808B), spreadRadius: .55, blurStyle: BlurStyle.outer),
          BoxShadow(color: Color(0x160E1E2A), blurRadius: 9, offset: Offset(0, 3)),
        ],
        borderRadius: BorderRadius.circular(22),
      ),
      child: Stack(children: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(12, 14, 19, 14),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              ExcludeSemantics(child: Image.asset('assets/review-envelope.png',
                width: 44, height: 48, fit: BoxFit.contain)),
              const SizedBox(width: 8),
              const SizedBox(height: 44, child: VerticalDivider(width: 1,
                color: Color(0x26654B13))),
              const SizedBox(width: 10),
              Expanded(child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min, children: [
                  Text(t('reviewTitle'), style: const TextStyle(
                    fontSize: 14, fontWeight: FontWeight.w700, color: ink)),
                  const SizedBox(height: 5),
                  ExcludeSemantics(child: FittedBox(fit: BoxFit.scaleDown,
                    child: Row(mainAxisSize: MainAxisSize.min,
                      children: List.generate(5, (_) => const Icon(
                        Icons.star_rounded, color: Color(0xFFF4AD00), size: 19))))),
                ],
              )),
              const SizedBox(width: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 96),
                child: DecoratedBox(
                  decoration: AppGlass.selected,
                  child: FilledButton(
                    key: const ValueKey('review-rate'),
                    style: FilledButton.styleFrom(
                      foregroundColor: ink, backgroundColor: Colors.transparent,
                      disabledBackgroundColor: Colors.transparent,
                      minimumSize: const Size(78, 34),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7)),
                    onPressed: busy ? null : _rate,
                    child: busy ? const SizedBox.square(dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2, color: ink))
                      : Text(t('reviewRate'), textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                  ),
                ),
              ),
            ]),
            if (failed) Semantics(liveRegion: true, child: Text(t('reviewFailure'),
              textAlign: TextAlign.center, style: const TextStyle(color: ink, fontSize: 12))),
          ]),
        ),
        PositionedDirectional(end:0,top:0,child:IconButton(
          constraints: const BoxConstraints.tightFor(width: 26, height: 26),
          padding: EdgeInsets.zero, style: IconButton.styleFrom(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
          key: const ValueKey('review-close'),tooltip:t('reviewClose'),
          onPressed:_close,icon:const Icon(Icons.close,size:16,color:AppColors.homeTextTertiary),
        )),
      ]),
    );
  }
}
