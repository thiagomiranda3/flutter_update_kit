# Move a signed desktop release

Use a separate channel prefix per application, platform and architecture.
Keep a local copy of every promoted policy and of every file it names.
The kit runs no delivery service. Use the provider's own access policy,
audit trail, retention and billing controls.

| Source | List or fetch previous | Upload | Promotion |
|---|---|---|---|
| Local export | Verified manifest and sibling installer | New private directory | Copy verified export to destination |
| Static HTTPS | Direct HTTPS feed | Stage in local document root | Atomic feed rename under publisher lock |
| GitHub Releases | Up to 10 pages with optional API token | Draft for existing tag via gh | Review and publish in GitHub |
| GitLab, Gitea | Up to 10 pages, public asset URLs | Use provider CI | Use provider release controls |
| S3, R2, MinIO, B2 | Direct public feed, no bucket listing | Temporary conditional PUT | Verify files then conditional PUT of feed |
| Azure Blob | Direct public feed, no container listing | Temporary block blob PUT | Same feed check and conditional write |

## Retrieve an installer

Run from this checkout after setting the new version in pubspec.yaml.
The project controls the app, channel, target, minimum sequence, optional ABI
and verification key. The artifact must precede the new version and configured
sequence. Cache hits recheck the file and remote manifest. Use the returned
`autoMapFrom` file as a transfer seed. Preserve the original source trees
separately for module and code planning.

```sh
kit() { fvm dart run bin/update_kit.dart "$@"; }
kit fetch-previous update_kit.yaml --feed private-cache
kit fetch-previous update_kit.yaml --feed private-cache --github-token-stdin < protected-token
kit fetch-previous update_kit.yaml --gitlab private-cache https://gitlab.example.org/api/v4/projects/123/releases
kit fetch-previous update_kit.yaml --gitea private-cache https://git.example.org/api/v1/repos/owner/app/releases
```

Use a GitHub project for the second form. A private token authorizes API
requests only. An authenticated asset redirect can hand off to a GitHub CDN
without credentials. Use the static project form for the last two commands.
Append `--token-stdin < protected-token` for private release **metadata**.
The [GitLab](https://docs.gitlab.com/api/releases/) link URL or
[Gitea](https://docs.gitea.com/api/1.24/) attachment URL must point directly
to a file on the configured HTTPS feed origin. No credentials follow it.
Host public downloads separately if a provider requires an authenticated
redirect. The selected SemVer tag must match the verified release version.
Use distinct repositories or channels with unambiguous release assets.
The latest matching tag with a manifest wins within the scanned pages.
A missing installer can justify a full build. Stop and investigate any
signature, ABI, policy or checksum mismatch.

## Check private GETs before rollout

Use the signed local manifest and independently pinned verification key.
Supply the canonical feed address without a query string. Pass a JSON object
on standard input with temporary read URLs keyed by exact filenames.
Include compressed sidecars and, for `--live`, the `update.json` grant.
Limit input to 128 KiB of ASCII and each URL to 16 KiB. Keep grants out
of logs and the export. Redirects and changes to the origin or path fail.

```sh
fvm dart run bin/update_kit.dart verify-remote out/update.json "$PUBLIC_KEY" \
  https://storage.example.org/beta/update.json --get-urls-stdin --live --json < "$GET_GRANTS_FILE"
```

Each installer or sidecar grant must allow both the full GET and a GET with
`Range: bytes=0-0`. Allow time for both requests. The check downloads full
objects and may incur egress charges. Omit `--live` to verify staged objects
before switching the feed. The `dev.4` publisher requires public reads.
The source checkout adds [private publication](#publish-with-private-read-access).

The [private HTTPS test](../test/https_publication_test.dart) denies a bare
URL, checks the signed feed and installer, requests a one-byte range and
reuses a 2 MiB local prefix. A test query token simulates the gateway.
Private S3 and R2 grants still require a deployment trial.

## Stage on an object store

These profiles implement a single-object HTTP contract tested with local
doubles. Verify support with a disposable bucket before production. In
particular, require [conditional object writes](https://docs.aws.amazon.com/AmazonS3/latest/userguide/conditional-writes.html),
a strong ETag on the current feed and direct byte ranges. The Azure
profile also sets [x-ms-blob-type to BlockBlob](https://learn.microsoft.com/en-us/rest/api/storageservices/put-blob).
Use a publisher-controlled gateway if the storage endpoint cannot enforce
these preconditions or requires distinct read and write origins. A provider
that silently ignores the conditions is unsuitable. Never overwrite a
previously published payload.

Have your CI signer produce temporary PUT URLs keyed by exact asset basename
in a private JSON object. Keep it under 128 KiB. The URL origin and path must
match the public object, with authorization in the query. Use separate grants
for staging and promotion. For example, a stage with a single installer takes
`{"v2.0.0-2-demo.AppImage":"https://objects.example.org/linux/v2.0.0-2-demo.AppImage?temporary=REPLACE"}`.
The promotion input contains only `update.json`. Do not commit either file.
The client streams one PUT per file. There is no multipart upload or
server-side signing by the kit.

```sh
url=https://objects.example.org/linux/update.json
manifest=release/update.json
kit publish --provider s3 "$manifest" "$PUBLIC_KEY" "$url" --dry-run
kit publish --provider s3 "$manifest" "$PUBLIC_KEY" "$url" < private/stage.json
kit verify-remote "$manifest" "$PUBLIC_KEY" "$url"
kit publish --provider s3 "$manifest" "$PUBLIC_KEY" "$url" --promote < private/commit.json
kit verify-remote "$manifest" "$PUBLIC_KEY" "$url" --live --json
```

Choose `s3`, `r2`, `minio`, `b2` or `azure`. Preview verifies the local
inventory without contacting the provider. Stage uses `If-None-Match: *`.
A collision requires a full byte check. Retry interrupted stages with new
grants and the identical signed export. Keep incomplete objects private.
When a server accepts a partial object under an immutable name, choose a
new name and sign a new policy. Never purge files still in use.

Promotion checks all staged digests and ranges before using the current
feed ETag with `If-Match` or creating the first feed with `If-None-Match`.
After competing writes or a timeout, read the current policy before retrying.
Recheck CDN locations independently. Immutable payloads get a one-year
cache lifetime and the feed uses `no-cache`. Each check incurs full GET
traffic plus one-byte range probes. The gateway and publisher pay the
storage, requests and egress charges under their own agreements.
The object profiles require the existing signer. Use the [static rotation
procedure](../MIGRATION.md#rotate-an-existing-static-feeds-signing-key) when
changing signing authority.

## Move storage without losing policy history

1. Preserve the stable publisher URL or ship a trusted host with a mirror
   **before** switching off the old origin. Mirror base URLs end in a slash.
   A client using an unreachable hardcoded URL without a mirror needs an
   authenticated host upgrade or manual reinstall. A permanent 404 is not
   a transient outage.
2. Copy still-referenced immutable files first and verify them independently.
   Stage the same signed feed on both origins. Compare sequence, version,
   channel, target, withdrawals and body bytes with your backup. Serve the
   repaired release at a higher sequence with every previous revocation.
3. Rehearse returning clients, including a device that missed the withdrawal.
   The [two-origin test](../test/host_migration_test.dart) used two loopback
   HTTPS ports with independent test certificates. An installed 1.0.0 client
   in the 5% cohort remembered sequence 1. After origin shutdown its fixed
   URL failed. With a configured mirror it read sequence 4, rejected the old
   staged 2.0.0 and verified 3.0.0. No other HTTP origin was requested.
4. Keep the original verification key as the storage identity during overlap.
   Add the new public key through a trusted host release, raise the policy
   floor, then retire the original key. The [rotation test](../test/https_withdrawal_test.dart)
   demonstrates why a client missing the new key cannot follow the replacement
   automatically. A lost sole key needs recovery through another trusted
   distribution channel. Never trust a replacement key from the feed.

A second operator should rehearse from the source revision, SDK pin,
application signing configuration, protected keys and independent public
fingerprints, manifest archive, release inventory, origin settings and
operator access instructions. Record the oldest client that recovers,
which versions needed a host upgrade and the date of the last good backup.
Keep secrets out of support transcripts.

### Restore the retained test inventory with another operator

Use kit `cc02cde` or later on Linux or macOS with OpenSSL, the pinned Flutter SDK and the prefilled
pub cache. Both operators work offline with their own clean source copies.
The first operator creates the inventory at an unused path.

```sh
umask 077
git archive HEAD > source.tar
fvm dart run tool/backup_drill.dart "$PWD/disposable-backup"
```

Retain the kit source archive, the four numbered release folders with their
original signed manifests and inert payloads, and inventory.json. Give the
second operator the source revision and the printed inventory SHA-256
through a separate trusted channel. This fixture creates disposable signers
and retains only public keys. It can restore existing signed publications.
Issuing a new policy in production requires protected signing access.

The second operator extracts the supplied source into an empty directory,
checks its commit and runs the following there after setting both variables
to the supplied absolute backup path and independent digest.

```sh
git get-tar-commit-id < ../source.tar
fvm flutter pub get --offline
KIT_TEST_BACKUP="${BACKUP:?}" KIT_TEST_FINGERPRINT="${FINGERPRINT:?}" \
  fvm flutter test --no-pub -r expanded test/host_migration_test.dart
```

An invalid digest must fail before either listener starts. The test checks
all four inventories before staging on loopback. It uses the earlier key
for sequences 1–3 and the replacement for 4. The original 1.0.0 client
misses the pause and withdrawal. A fixed dead URL fails, as does a client
with the mirror but only the old key. With the mirror, overlapping trust
and floor 4, the client replaces its pending 2.0.0 with verified 3.0.0.
Retiring the old key preserves the revocation and verified pending file.
The drill never launches a payload or changes global trust.

On 20 December 2026, a second automated operator used a clean archive of
`cc02cde00ae27f8d46e15d5ae5efc2c9a9511fe3` on macOS arm64 with external
IP connections blocked. Verification passed with the retained nine-file
test backup. An altered inventory fingerprint and a one-bit change to a
copy of 4/v3.AppImage each failed with exit 1. All originals were unchanged.
This tests recovery of signed files and trust continuity. The exercise
does not demonstrate independent custody of production keys.

## Publish with private read access

**Unreleased in this checkout.** For `s3`, `r2`, `minio`, `b2` or `azure`,
add `--private-reads` to both phases. Feed the command one private ASCII
JSON object of at most 128 KiB on standard input. Use two maps keyed by
exact basenames. A single-file stage has this structure with dummy grants.

```json
{
  "get": {
    "update.json": "https://objects.example.org/linux/update.json?read=REPLACE",
    "v2.AppImage": "https://objects.example.org/linux/v2.AppImage?read=REPLACE"
  },
  "put": {
    "v2.AppImage": "https://objects.example.org/linux/v2.AppImage?write=REPLACE"
  }
}
```

Include GET grants for the feed and every asset and sidecar in **both**
phases. For promotion, replace the entire `put` map with a single grant
for `update.json`. Generate fresh grants for retries. Keep signed URLs
out of shell arguments, app manifests, logs and version control.

```sh
kit publish --provider minio "$manifest" "$PUBLIC_KEY" "$url" --private-reads < "$STAGE_GRANTS"
kit publish --provider minio "$manifest" "$PUBLIC_KEY" "$url" --private-reads --promote < "$PROMOTION_GRANTS"
kit verify-remote "$manifest" "$PUBLIC_KEY" "$url" --get-urls-stdin --live < "$GET_GRANTS"
```

The verifier takes only the contents of the `get` map. Grants must retain
the exact origin and path and support full and one-byte range reads without
redirects. Authenticated requests for missing keys must return 404, including
the first feed. A 403 stops publication. A gateway may be needed for stores
that hide missing keys. Existing assets are checked byte for byte before
promotion. New private writes specify `Cache-Control: private, no-store`.
Configure bucket access controls separately.

The [MinIO rehearsal](../tool/rehearse_minio.py) ran at `008f5e1` with
MinIO RELEASE.2025-10-15T17-29-55Z and boto3 1.45.5. From a checkout with
FVM, OpenSSL and boto3, run `python3 -B tool/rehearse_minio.py --minio /path/to/minio`.
It starts a temporary server on loopback HTTPS with disposable storage
and trust scoped to the test clients. Three releases passed staging,
retry, conditional promotion, full reads and ranges. Anonymous requests
and an expired grant were rejected. A follow-up stopped the v2 PUT halfway
after the server acknowledged the headers with HTTP 100. The missing object
returned 404 and v1 remained live. A retry succeeded and a stale write using
the v1 ETag returned 412 after v2 promotion. Live S3 and R2 still need
separate tests.
