// Exercise the same contract in separate processes with independent package
// resolution. This file must compile against the published preview.
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Future<void> main(List<String> args) => run(args.single);

Future<void> run(
  String step, {
  Future<Release> Function(Directory)? native,
}) async {
  final root = Directory('../state');
  final signer = await Ed25519().newKeyPairFromSeed(
    base64Decode(await stdin.transform(utf8.decoder).join()),
  );
  final key = base64Encode((await signer.extractPublicKey()).bytes);
  final file = File('${root.path}/feed.json');
  final requests = <String>[];
  final kit = UpdateKit(
    app: 'interop',
    channel: 'stable',
    target: 'linux-x64',
    current: '1.0.0',
    abi: 'v1',
    feed: Uri.https('updates.example', '/feed.json'),
    storage: root,
    publicKey: key,
    client: MockClient((r) async {
      final name = r.url.pathSegments.last;
      requests.add(name);
      if (!['main.evc', 'feed.json', 'demo.AppImage'].contains(name)) {
        throw StateError('Unexpected download: $name');
      }
      return http.Response.bytes(
        await File('${root.path}/$name').readAsBytes(),
        200,
      );
    }),
  );
  void check(bool value) {
    if (!value) throw StateError('Interop failed $step $requests');
  }

  Future<String?> boot() async => (await kit.boot(utf8.decode))?.value;
  Future<void> issue(int seq, {Set<String> revoked = const {}}) async {
    final version = '1.$seq.0';
    final module = await File('${root.path}/main.evc').writeAsString(version);
    final release = Release(
      app: 'interop',
      channel: 'stable',
      target: 'linux-x64',
      abi: 'v1',
      version: version,
      sequence: seq,
      baseline: '1.0.0',
      module: await Artifact.fromFile(module),
      revoked: revoked,
    );
    await file.writeAsString(await release.sign(signer));
  }

  Future<void> activate(int seq) async {
    await issue(seq);
    await kit.download((await kit.check())!);
    check(await boot() == '1.$seq.0');
    check(requests.join(',') == 'feed.json,main.evc');
  }

  switch (step) {
    case 'base':
      await activate(1);
      await kit.confirm();
    case 'trial':
      check(await boot() == '1.1.0');
      await activate(2); // Exit before confirmation.
    case 'recover':
      check(await boot() == '1.1.0');
      check(requests.isEmpty);
      await activate(3);
      await kit.confirm();
    case 'next':
      check(await boot() == '1.3.0');
      await file.writeAsString(await (await native!(root)).sign(signer));
      check((await kit.check())?.kind == UpdateKind.installer);
    case 'installer':
      final offer = (await kit.check())!;
      check(offer.kind == UpdateKind.installer);
      await kit.download(offer);
      check(requests.join(',') == 'feed.json,demo.AppImage');
      check((await kit.pendingInstaller())?.version == '1.4.0');
    case 'restore':
      check((await kit.pendingInstaller())?.version == '1.4.0');
      check(await boot() == '1.3.0');
      check(requests.isEmpty);
    case 'withdraw':
      await issue(5, revoked: {'1.4.0'});
      check((await kit.check())?.kind == UpdateKind.module);
      check(await kit.pendingInstaller() == null);
    case 'offline':
      check(await kit.pendingInstaller() == null);
      check(await boot() == '1.3.0');
      check(requests.isEmpty);
    default:
      throw ArgumentError(step);
  }
  kit.dispose();
  stdout.writeln('Passed $step requests: $requests');
}
