// Flutter release fixture for AOT recovery and desktop package installation.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_update_kit/supervisor.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  const version = String.fromEnvironment(
    'KIT_PACKAGE_VERSION',
    defaultValue: '2.0.0',
  );
  if (Platform.environment['KIT_FRAME_DIR'] case final String path
      when Platform.isLinux || Platform.isWindows) {
    try {
      await _renderEditor(path, version);
    } catch (error) {
      stderr.writeln('Editor probe failed in $version: $error');
      exit(1);
    }
    exit(0);
  }
  runApp(const SizedBox.shrink());
  await WidgetsBinding.instance.waitUntilFirstFrameRasterized;
  final profile = Platform.environment['UPDATE_PROFILE'];
  final action = Platform.environment['KIT_PROFILE_ACTION'];
  if (profile != null && action != null) {
    final data = File('$profile/request');
    final saved = await data.readAsString();
    if (version == '1.0.0') {
      if (action != 'fail' || saved != 'draft') exit(11);
      await File('$profile/recovered').writeAsString(version, flush: true);
    } else if (action == 'migrate') {
      if (saved != 'draft') exit(12);
      await data.writeAsString('draft-v2', flush: true);
    } else {
      if (saved != 'draft-v2') exit(13);
      await data.writeAsString('new-edit', flush: true);
    }
    await reportHealthy();
    exit(version == '2.0.0' && action == 'fail' ? 17 : 0);
  }
  if (Platform.isLinux) {
    stdout.writeln('Rendered Flutter package $version');
    await stdout.flush();
  }
  exit(42);
}

// Keep the saved request distinct from the edits restored across restarts.
Future<void> _renderEditor(String path, String version) async {
  const saved = 'GET /requests';
  const first = TextEditingValue(
    text: 'GET /requests?q=café',
    selection: TextSelection(baseOffset: 16, extentOffset: 20),
  );
  const second = TextEditingValue(
    text: 'GET /requests?q=chá',
    selection: TextSelection(baseOffset: 19, extentOffset: 16),
  );
  final (name, expected) = switch (version) {
    '1.0.0' => ('first-frame', first),
    '2.0.0' => ('next-frame', first),
    '3.0.0' => ('third-frame', second),
    _ => throw StateError('Unknown package version $version'),
  };
  final request = File('$path/saved-request.txt');
  final draft = File('$path/draft.json');
  final editor = TextEditingController();
  final focus = FocusNode();
  if (version == '1.0.0') {
    await request.writeAsString(saved, flush: true);
    editor.value = first;
  } else {
    editor.value = TextEditingValue.fromJSON(
      jsonDecode(await draft.readAsString()) as Map<String, dynamic>,
    );
  }
  runApp(
    WidgetsApp(
      color: const Color(0xffffffff),
      builder: (context, child) => EditableText(
        controller: editor,
        focusNode: focus,
        style: const TextStyle(color: Color(0xff000000)),
        cursorColor: const Color(0xff000000),
        backgroundCursorColor: const Color(0xffffffff),
      ),
    ),
  );
  await WidgetsBinding.instance.waitUntilFirstFrameRasterized;
  if (editor.value != expected || await request.readAsString() != saved) {
    throw StateError('Request, draft or selection changed in $version');
  }
  if (version == '2.0.0') {
    editor.value = second;
    await WidgetsBinding.instance.endOfFrame;
    if (editor.value != second) throw StateError('Second edit lost');
  }
  if (version != '3.0.0') {
    await draft.writeAsString(jsonEncode(editor.value.toJSON()), flush: true);
  }
  if (Platform.environment['KIT_MEASURE_RSS'] == '1') {
    await File('$path/$name.rss').writeAsString(ProcessInfo.maxRss.toString());
  }
  final marker = await File('$path/$name.tmp')
      .writeAsString(version, flush: true);
  await marker.rename('$path/$name');
}
