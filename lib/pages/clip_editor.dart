import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app/app_theme.dart';
import '../capture/native_capture.dart';
import '../data/saved_recordings.dart';
import '../i18n/app_strings.dart';

class ClipEditor {
  static const _channel = MethodChannel('selfie_prompt/capture');

  static Future<String?> save({
    required String path, required bool audio, required double duration,
    required int bytes, required String title, required String lang,
  }) async {
    final created = DateTime.now().millisecondsSinceEpoch;
    SavedItem item(String? asset) => SavedItem(
      id: path.split('/').last, path: path, kind: audio ? 'audio' : 'video',
      assetId: asset, duration: duration, sizeBytes: bytes,
      createdAtMs: created, promptTitle: title, title: title,
    );
    final library = SavedRecordings.instance;
    await library.add(item(null));
    if (audio) return null;
    try {
      final album = await NativeCaptureService().saveVideoToPhotos(path);
      if (album.saved) {
        await library.add(item(album.assetId));
        return null;
      }
      return AppStrings.text(lang,'videoSavedNoAlbum',{'e':album.errorMessage ?? album.errorCode ?? ''});
    } catch (error) {
      return AppStrings.text(lang,'videoSavedNoAlbum',{'e':'$error'});
    }
  }

  static Future<bool> open(BuildContext context, String setting, {String? path, String title = ''}) async {
    final lang = AppStrings.resolve(setting);
    String t(String key) => AppStrings.text(lang,key);
    void notify(String text) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
    const labels = [
      'editTab', 'goEdit', 'importMovie', 'speed', 'editCaption', 'restore', 'onlyCaption', 'pickWords', 'search', 'selectPauses', 'deselectAll', 'retranscribe', 'download', 'processing', 'empty', 'unsupported', 'invalidMedia', 'notice', 'done', 'back', 'requires26', 'clipHint', 'save', 'cancel', 'delete', 'pause', 'settings',
    ];
    try {
      final output = await _channel.invokeMapMethod<String,dynamic>('editClip', {
        'path': path, 'locale': AppStrings.recognitionLocale(setting),
        'labels': {for (final key in labels) key: t(key)},
      });
      if (output == null) return false;
      final audio = output['audio'] == true;
      final warning = await save(
        path: output['path'] as String, audio: audio, title: title, lang: lang,
        duration: (output['duration'] as num).toDouble(), bytes: output['bytes'] as int,
      );
      notify(warning ?? t(audio ? 'audioSaved' : 'videoSaved'));
      return true;
    } on PlatformException catch (error) {
      notify(error.code == 'requires26' ? t('requires26') : error.message ?? t('invalidMedia'));
    } on MissingPluginException {
      notify(t('requires26'));
    } catch (error) {
      notify('$error');
    }
    return false;
  }
}

class ClipHome extends StatefulWidget {
  final String setting;
  final VoidCallback onRecord;
  final VoidCallback onSaved;
  const ClipHome({super.key, required this.setting, required this.onRecord, required this.onSaved});

  @override
  State<ClipHome> createState() => _ClipHomeState();
}

class _ClipHomeState extends State<ClipHome> {
  bool busy = false;
  Future<void> _pick() async {
    setState(() => busy = true);
    final exported = await ClipEditor.open(context,widget.setting);
    if (!mounted) return;
    setState(() => busy = false);
    if (exported) widget.onSaved();
  }

  @override
  Widget build(BuildContext context) {
    String t(String key) => AppStrings.text(AppStrings.resolve(widget.setting),key);
    Widget action(String key, IconData icon, Color color, VoidCallback tap) => FilledButton.icon(
      onPressed: busy ? null : tap, icon: Icon(icon), label: Text(t(key)),
      style: FilledButton.styleFrom(backgroundColor: color, foregroundColor: AppColors.homeText,
        minimumSize: const Size.fromHeight(54), shape: const StadiumBorder()),
    );
    return ListView(padding: const EdgeInsets.all(18), children: [
      Material(color: AppColors.homeCard, shape: AppColors.cardShape,
        child: Padding(padding: const EdgeInsets.all(24), child: Column(children: [
          const Icon(Icons.content_cut_rounded,size: 42,color: AppColors.homeText),
          const SizedBox(height: 14),
          Text(t('clipHint'),textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 17,height: 1.4,color: AppColors.homeText)),
          const SizedBox(height: 24),
          action('importMovie',Icons.video_library_outlined,AppColors.accent,_pick),
          const SizedBox(height: 12),
          action('record',Icons.videocam_outlined,AppColors.lightControl,widget.onRecord),
        ]))),
    ]);
  }
}
