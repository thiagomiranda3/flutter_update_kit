// Publication can drop transport hints, never signed policy or artifact hashes.
import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';

void main() {
  final digest = 'a' * 64;
  final full = Artifact('app.exe', 1024 * 1024, digest);
  final fixed = Artifact(full.name, full.size, full.digest, blocks: [digest]);
  final compressed = Artifact(
    full.name,
    full.size,
    full.digest,
    chunks: [ContentChunk(full.size, digest, 500, 'b' * 64)],
  );
  Release release(Artifact asset, String notes) => Release(
    app: 'demo',
    channel: 'stable',
    version: '2.2.0',
    target: 'windows-x64',
    abi: 'abi1',
    baseline: '1.0.0',
    sequence: 5,
    revoked: {'1.0.1'},
    mandatoryAfter: DateTime.utc(2030, 1, 2),
    notes: notes,
    installer: asset,
    aot: Artifact('code.aot', 123, 'c' * 64),
  );
  test('account for UTF-8 notes, padding and every envelope byte', () async {
    final key = await Ed25519().newKeyPair();
    for (final text in ['A', 'á', '☀', 'atualização 🎉', '"\n']) {
      final original = release(fixed, text);
      expect(original.fitForPublication(), same(original));
      expect(
        original.signedManifestBytes,
        utf8.encode(await original.sign(key)).length,
      );
    }
  });
  for (final asset in [fixed, compressed]) {
    test(
      'fit an emergency withdrawal near the limit (Zstandard=${asset.hasZstd})',
      () async {
        final key = await Ed25519().newKeyPair();
        final space =
            Release.maxManifestBytes - release(asset, '').signedManifestBytes;
        final notes = 'x' * (space ~/ 4 * 3);
        final source = release(asset, notes);
        expect(source.fitForPublication(), same(source));
        final blocked = {source.version, '1.0.2', '1.0.3', '1.0.4', '1.0.5'};
        final policy = source.withRevocations(
          nextSequence: 6,
          versions: blocked,
        );
        expect(
          policy.signedManifestBytes,
          greaterThan(Release.maxManifestBytes),
        );
        await expectLater(policy.sign(key), throwsFormatException);
        final compact = policy.fitForPublication();
        final actual = await compact.sign(key);
        final expected = await release(
          full,
          notes,
        ).withRevocations(nextSequence: 6, versions: blocked).sign(key);
        expect(actual, expected);
        expect(compact.signedManifestBytes, actual.length);
        final verified = await Release.verify(
          actual,
          await key.extractPublicKey(),
        );
        expect(verified.rollout, 0);
        expect(verified.revoked, {'1.0.1', ...blocked});
        expect(verified.aot!.digest, 'c' * 64);
        expect(verified.installer!.digest, digest);
        expect(verified.installer!.hasZstd, isFalse);
        expect(verified.notes, notes);
      },
    );
  }

  test('never truncate notes when no transfer plan fits', () {
    for (final asset in [full, compressed]) {
      expect(
        release(asset, 'á' * 70000).fitForPublication,
        throwsFormatException,
      );
    }
  });
}
