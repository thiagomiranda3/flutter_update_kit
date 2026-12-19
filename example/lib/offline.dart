// Offline demo. An ephemeral fixture signs a local overlay. Real releases
// must sign outside the app and embed only the trusted public key.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_update_kit/desktop.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:flutter_update_kit/overlay.dart';
import 'package:flutter_update_kit/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const labels = 'assets/en.arb', theme = 'assets/theme.json';

Future<FlutterUpdateKit> createDemo(Directory root) async {
  final key = await Ed25519().newKeyPair();
  final bytes = utf8.encode(
    jsonEncode({
      labels: base64Encode(utf8.encode('{"title":"Update applied"}')),
      theme: base64Encode(utf8.encode('{"mode":"dark"}')),
    }),
  );
  final manifest = await Release(
    app: 'demo',
    channel: 'beta',
    target: 'desktop',
    version: '1.1.0',
    baseline: '1.0.0',
    abi: 'theme-v1',
    notes: 'Apply a dark theme and a new title while keeping your draft.',
    module: Artifact(
      'demo.overlay',
      bytes.length,
      sha256.convert(bytes).toString(),
    ),
  ).sign(key);
  final client = MockClient(
    (r) async => r.url.path.endsWith('.json')
        ? http.Response(manifest, 200)
        : http.Response.bytes(bytes, 200),
  );
  final kit = UpdateKit(
    app: 'demo',
    channel: 'beta',
    target: 'desktop',
    current: '1.0.0',
    abi: 'theme-v1',
    storage: root,
    overlays: true,
    publicKey: base64Encode((await key.extractPublicKey()).bytes),
    feed: Uri.https('updates.invalid', '/beta.json'),
    client: client,
  );
  return FlutterUpdateKit.initialize(
    kit: kit,
    prepareToQuit: () async => false,
    quit: () async {},
    immediately: false,
    autoDownload: false,
    checkInterval: null,
  );
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final dir = await Directory.systemTemp.createTemp('update-demo-');
  runApp(Demo(session: await createDemo(dir), root: dir));
}

class Demo extends StatefulWidget {
  final FlutterUpdateKit session;
  final Directory root;
  const Demo({super.key, required this.session, required this.root});
  @override
  State<Demo> createState() => _DemoState();
}

class _DemoState extends State<Demo> {
  String title = 'Update Kit';
  bool dark = false;
  Future<void> _apply() async {
    final kit = widget.session.updater.kit;
    late String nextTitle;
    late bool nextDark;
    final previousTitle = title;
    final previousDark = dark;
    await kit.activateAssets(
      allowed: {labels, theme},
      validate: (assets) async {
        nextTitle = (await assets.translations(labels, {'title'}))['title']!;
        nextDark = await assets.theme(theme, (data) => data['mode'] == 'dark');
      },
      present: (_) async {
        if (!mounted) throw StateError('Page closed');
        setState(() {
          title = nextTitle;
          dark = nextDark;
        });
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted || title != nextTitle || dark != nextDark) {
          throw StateError('Presentation changed');
        }
      },
      restore: () async {
        if (!mounted) return;
        setState(() {
          title = previousTitle;
          dark = previousDark;
        });
      },
    );
  }

  @override
  void dispose() {
    final root = widget.root;
    unawaited(widget.session.close().then((_) => root.delete(recursive: true)));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    theme: ThemeData(brightness: dark ? Brightness.dark : Brightness.light),
    home: Scaffold(
      appBar: AppBar(title: Text(title)),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const TextField(
              decoration: InputDecoration(
                labelText: 'Write a draft before updating',
              ),
            ),
            const SizedBox(height: 24),
            UpdatePanel(updater: widget.session.updater, activate: _apply),
          ],
        ),
      ),
    ),
  );
}
