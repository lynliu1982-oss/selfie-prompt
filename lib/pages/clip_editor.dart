import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app/app_theme.dart';
import '../capture/native_capture.dart';
import '../data/saved_recordings.dart';
import '../data/usage_counter.dart';
import '../i18n/app_strings.dart';

class ClipEditor {
  static const _channel = MethodChannel('selfie_prompt/capture');

  // 保存名后缀：分清原始录制还是剪辑出来的，11语种。
  static const _originTag = {
    'zh': ['原始录制', '剪辑'], 'zh-Hant': ['原始錄製', '剪輯'],
    'en': ['Original', 'Edited'], 'ja': ['元の録画', '編集済み'],
    'ko': ['원본 녹화', '편집본'], 'es': ['Grabación original', 'Editado'],
    'fr': ['Enregistrement original', 'Monté'], 'de': ['Originalaufnahme', 'Geschnitten'],
    'pt': ['Gravação original', 'Editado'], 'ru': ['Оригинал', 'Смонтировано'],
    'ar': ['التسجيل الأصلي', 'مُحرَّر'],
  };

  static Future<String?> save({
    required String path, required bool audio, required double duration,
    required int bytes, required String title, required String lang,
    bool edited = false,
  }) async {
    final created = DateTime.now().millisecondsSinceEpoch;
    final tag = (_originTag[lang] ?? _originTag['en']!)[edited ? 1 : 0];
    final name = title.isEmpty ? tag : '$title · $tag';
    SavedItem item(String? asset) => SavedItem(
      id: path.split('/').last, path: path, kind: audio ? 'audio' : 'video',
      assetId: asset, duration: duration, sizeBytes: bytes,
      createdAtMs: created, promptTitle: title, title: name,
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

  /// 打开剪辑器；点「存储」导出成功后返回保存的种类（'video'/'audio'），取消返回 null。
  static Future<String?> open(BuildContext context, String setting, {String? path, String title = ''}) async {
    final lang = AppStrings.resolve(setting);
    String t(String key) => AppStrings.text(lang,key);
    void notify(String text) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
    const labels = [
      'editTab', 'goEdit', 'importMovie', 'speed', 'editCaption', 'restore', 'onlyCaption', 'pickWords', 'search', 'selectPauses', 'deselectAll', 'retranscribe', 'download', 'processing', 'empty', 'unsupported', 'invalidMedia', 'notice', 'done', 'back', 'requires26', 'save', 'cancel', 'delete', 'pause', 'settings',
    ];
    try {
      final output = await _channel.invokeMapMethod<String,dynamic>('editClip', {
        'path': path, 'locale': AppStrings.recognitionLocale(setting),
        'labels': {for (final key in labels) key: t(key)},
      });
      if (output == null) return null;
      final audio = output['audio'] == true;
      final warning = await save(
        path: output['path'] as String, audio: audio, title: title, lang: lang, edited: true,
        duration: (output['duration'] as num).toDouble(), bytes: output['bytes'] as int,
      );
      UsageCounter.bump('edit_save');
      notify(warning ?? t(audio ? 'audioSaved' : 'videoSaved'));
      return audio ? 'audio' : 'video';
    } on PlatformException catch (error) {
      notify(error.code == 'requires26' ? t('requires26') : error.message ?? t('invalidMedia'));
    } on MissingPluginException {
      notify(t('requires26'));
    } catch (error) {
      notify('$error');
    }
    return null;
  }
}

class ClipHome extends StatefulWidget {
  final String setting;
  final VoidCallback onRecord;
  final ValueChanged<String> onSaved;
  const ClipHome({super.key, required this.setting, required this.onRecord, required this.onSaved});

  @override
  State<ClipHome> createState() => _ClipHomeState();
}

class _ClipHomeState extends State<ClipHome> {
  bool busy = false;
  Future<void> _pick() async {
    UsageCounter.bump('edit_import');
    setState(() => busy = true);
    final kind = await ClipEditor.open(context,widget.setting);
    if (!mounted) return;
    setState(() => busy = false);
    if (kind != null) widget.onSaved(kind);
  }

  @override
  Widget build(BuildContext context) {
    String t(String key) => AppStrings.text(AppStrings.resolve(widget.setting),key);
    Widget action(String key, IconData icon, bool primary, VoidCallback tap) => GlassAction(
      primary: primary, enabled: !busy, child: FilledButton.icon(
      onPressed: busy ? null : tap, icon: Icon(icon), label: Text(t(key)),
      style: FilledButton.styleFrom(backgroundColor: Colors.transparent, foregroundColor: AppColors.homeText,
        disabledBackgroundColor: Colors.transparent, disabledForegroundColor: AppColors.homeTextTertiary,
        minimumSize: const Size.fromHeight(54), shape: const StadiumBorder())),
    );
    return ListView(padding: const EdgeInsets.all(18), children: [
      GlassCard(
        child: Padding(padding: const EdgeInsets.all(24), child: Column(children: [
          const Icon(Icons.content_cut_rounded,size: 42,color: AppColors.homeText),
          const SizedBox(height: 24),
          action('importMovie',Icons.video_library_outlined,true,_pick),
          const SizedBox(height: 12),
          action('record',Icons.videocam_outlined,false,widget.onRecord),
        ]))),
    ]);
  }
}
