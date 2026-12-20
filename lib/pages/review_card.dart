// Flutter adaptation of app-review-kit/review-kit.js. All state is scoped
// to the iOS app. Stars are decorative, not a rating selector.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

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
    const ink = Color(0xFF431908);
    return Container(
      key: const ValueKey('review-card'),
      margin: const EdgeInsets.fromLTRB(16,4,16,6),
      decoration: BoxDecoration(
        gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
          colors: [Color(0xFFFFF2D2),Color(0xFFFFFAF0),Color(0xFFFFE9B9)]),
        border: Border.all(color: const Color(0xFFEDBB57)),
        borderRadius: BorderRadius.circular(22),
      ),
      child: Stack(children: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(12,14,38,12),
          child: Row(children: [
            const Flexible(flex: 1, child: FittedBox(child: ExcludeSemantics(
              child: SizedBox(width:78,height:78,child: Stack(alignment: Alignment.center,children:[
                Icon(Icons.drafts_rounded,size:76,color:Color(0xFFE3A550)),
                Positioned(top:3,child: Icon(Icons.favorite_rounded,size:44,color:Color(0xFFFFB508))),
                Positioned(bottom:0,child: Icon(Icons.mail_rounded,size:64,color:Color(0xFFFFE4A7))),
              ])),
            ))),
            const SizedBox(width: 8),
            Expanded(flex: 3,child: Column(mainAxisSize: MainAxisSize.min,children:[
              Text(t('reviewTitle'),textAlign:TextAlign.center,
                style: const TextStyle(fontSize:16,fontWeight:FontWeight.w700,color:ink)),
              const SizedBox(height:4),
              ExcludeSemantics(child:FittedBox(fit:BoxFit.scaleDown,child:Row(
                mainAxisSize:MainAxisSize.min,
                children:List.generate(5, (_) => const Icon(Icons.star_rounded,
                  color: Color(0xFFFFB000),size:30,
                  shadows:[Shadow(color:Color(0x66C77300),offset:Offset(0,1),blurRadius:2)])),
              ))),
              const SizedBox(height:6),
              FilledButton(
                key: const ValueKey('review-rate'),
                style: FilledButton.styleFrom(backgroundColor:const Color(0xFFFFCB20),
                  foregroundColor:ink,minimumSize:const Size(0,40),
                  padding:const EdgeInsets.symmetric(horizontal:14,vertical:8)),
                onPressed: busy ? null : _rate,
                child: busy ? const SizedBox.square(dimension:18,
                    child:CircularProgressIndicator(strokeWidth:2,color:ink))
                    : Text(t('reviewRate'),textAlign:TextAlign.center),
              ),
              if (failed) Semantics(liveRegion:true,child:Text(t('reviewFailure'),
                textAlign:TextAlign.center,style:const TextStyle(color:ink,fontSize:12))),
            ])),
          ]),
        ),
        PositionedDirectional(end:0,top:0,child:IconButton(
          key: const ValueKey('review-close'),tooltip:t('reviewClose'),
          onPressed:_close,icon:const Icon(Icons.close,size:19,color:ink),
        )),
      ]),
    );
  }
}
