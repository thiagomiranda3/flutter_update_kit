// Run unchanged with the checkout and independently resolved hosted releases.
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';

Future<void> main(List<String> args) async {
  final fixture = jsonDecode(await File(args[0]).readAsString());
  final key = SimplePublicKey(
    base64Decode(fixture['publicKey']),
    type: KeyPairType.ed25519,
  );
  final legacy = args[1] == 'preview';
  var count = 0;
  for (final item in fixture['cases']) {
    var accepted = false;
    try {
      await Release.verify(item['wire'], key);
      accepted = true;
    } on FormatException {
      // Only explicit format rejection counts. All unexpected failures escape.
    }
    if (accepted != item[legacy ? 'legacy' : 'accept']) {
      throw StateError('Unexpected ${args[1]} outcome for ${item['name']}');
    }
    count++;
  }
  if (count == 0) throw StateError('Empty feed corpus');
  stdout.writeln('${args[1]} verified $count feed cases');
}
