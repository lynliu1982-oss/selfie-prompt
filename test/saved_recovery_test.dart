import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:selfie_prompt_demo/data/saved_recordings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('move Documents, restore lost rows and preserve temporarily missing media', () async {
    final dir = await Directory.systemTemp.createTemp('saved-test');
    addTearDown(() => dir.delete(recursive:true));
    const channel = MethodChannel('selfie_prompt/capture');
    const key = 'saved_recordings_v1';
    const video = 'prompt_capture_20261217_141516.mp4';
    const audio = 'prompt_audio_20261217_151516.m4a';
    const absent = 'prompt_capture_20261217_121516.mp4';
    const edit = 'prompt_edit_11111111-2222-3333-4444-555555555555.mp4';
    Map<String,dynamic> row(String name) => {
      'id':name, 'path':'${dir.path}/$name', 'kind':name.endsWith('.m4a') ? 'audio':'video',
      'sizeBytes':123, 'createdAtMs':123, 'duration':2.5,
    };
    for (final name in [video,audio,edit]) {
      await File('${dir.path}/$name').writeAsString('test');
    }
    SharedPreferences.setMockInitialValues({key: jsonEncode([
      {...row(video),'path':'/old/Documents/$video','title':'title','assetId':'photos-id'},
      {...row(absent),'path':'/old/Documents/$absent'},
    ])});
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel,(call) async {
      if (call.method == 'getDocumentsDir') return dir.path;
      if (call.method == 'recoverRecordings') {
        final known = call.arguments['known'] as List;
        return [for (final name in [video, audio, edit])
          if (!known.contains(name) && await File('${dir.path}/$name').exists()) row(name)];
      }
      throw StateError(call.method);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel,null));
    final saved = SavedRecordings.instance;
    final list = await saved.load();
    expect(list.length,3);
    final old = list.singleWhere((e) => e.id == video);
    expect(old.path,'${dir.path}/$video');
    expect(old.assetId,'photos-id');
    expect(old.title,'title');
    expect(saved.countOf('audio'),1);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(key),contains(absent));
    expect(prefs.getString(key),isNot(contains(dir.path)));
    expect((await saved.load()).length,3);
    await prefs.setString(key,'[]');
    expect((await saved.load()).length,3);
    await saved.remove(audio);
    expect((await saved.load()).length,2);
  });
}
