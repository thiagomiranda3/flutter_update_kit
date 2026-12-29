# Signed release feed v1

This interoperable publisher profile describes `0.3.0-dev.6` and the behavior
of the hosted `0.3.0-dev.1` through `0.3.0-dev.5` clients. Test cases are in [feed-v1.json](../test/fixtures/feed-v1.json).
The payloads describe an inert six-byte file containing the ASCII word
`sample`. Never use a fixture verification key in a real application.

## Envelope and signed message

Serve a UTF-8 JSON object at the configured HTTPS URL, normally
`update.json`. Limit the entire response to **131,072 bytes**. Do not
emit duplicate member names, a byte order mark or trailing bytes.
Use standard padded Base64 for these two string members.

| Member | Bytes after Base64 decoding |
| --- | --- |
| `data` | UTF-8 JSON release object |
| `signature` | 64-byte Ed25519 signature |

1. Obtain the trusted 32-byte Ed25519 public key from the installed host.
   A host may provision additional keys and retire old keys. Ignore any
   trust settings in a response. Stop if no provisioned key remains valid.
2. Decode both members. Concatenate the **ASCII** bytes of
   `flutter_update_kit/v1`, one zero byte (`00` in hex), then **exactly**
   the decoded `data` bytes. Use ordinary Ed25519 verification over this
   complete byte string. Preserve spaces, Unicode and member order.
3. Only after successful verification, decode the release as UTF-8 and
   validate its fields. Re-encoding a parsed object can change the signed
   message. Outer whitespace is outside the signature but matters to
   equality of an already stored policy.
4. Reject malformed input, unsupported required capabilities, mismatched
   identity or an invalid transfer map before fetching a payload. No
   response supplies executable arguments, a signing key or a launch path.

## Release fields

Use integer JSON numbers for counts, offsets and byte sizes. Keep values
within each limit and within exact integer range on all readers. Omit
optional fields or use JSON null where the kit writer emits null.

| Member | Type and constraint |
| --- | --- |
| `app`, `target`, `channel` | Required nonempty strings. Match the installed host exactly, including architecture. |
| `version` | Required semantic version without build metadata. A stable release has no prerelease suffix. |
| `notes` | Required plain-text string, possibly empty. |
| `rollout` | Required integer from 0 to 100 inclusive. Zero pauses all cohorts. |
| `sparkle` | Required boolean. True requests a native macOS handoff. |
| `sequence` | Nonnegative integer. Missing means 0 for legacy feeds. Use a positive, monotonically increasing value for new policies. |
| `revoked` | Array of withdrawn version strings, initially empty. Nonempty requires positive sequence. |
| `mandatory`, `mandatoryAfter` | Boolean default false and optional UTC ISO 8601 timestamp. Either a true flag or a deadline requires 100% rollout. |
| `abi`, `baseline` | Optional compatibility strings. A baseline identifies the exact installed version and must precede the new release. |
| `installer`, `module`, `aot` | Optional artifact descriptors. Supply an installer, a module or a Sparkle handoff. |
| `requiredFeatures` | Reserved. Omit or send an empty array. See the migration rule below. |

Hosts may ignore unknown **optional** members. The kit writer may drop
them when reissuing a policy. Use a new sequence for every change.

### Artifacts and transfer maps

An artifact has a string `name` matching the complete ASCII expression
`[A-Za-z0-9][A-Za-z0-9._+-]{0,179}`, a positive integer `size` up to
2,147,483,648 bytes and a string `sha256` containing 64 lowercase hex
digits for the entire uncompressed file. Publish each file once at its
own basename beside the manifest or as a release asset. Never allow path
separators, escapes, traversal, query strings, fragments or absolute URLs.
Keep copies private until verified. Match both length and full digest
even after successful block checks.

Use at most one nonempty range map. A full artifact must remain available.

* `blocks` is an array of SHA-256 hex strings in file order, one per
  2,097,152-byte block including the possibly shorter final block.
* `fastcdc1` is an array of up to 1,150 rows of
  `[decodedBytes, sha256]`. Sizes sum to the file size. Each is from
  262,144 through 4,194,304 except the last, which may be as small as one.
  Offsets are cumulative. Readers can use the signed boundaries directly.
* For independent Zstandard frames, **all** FastCDC rows instead use
  `[decodedBytes, sha256, frameBytes, frameSha256]`. Limit the array to
  570 rows and each compressed frame to 1–4,259,840 bytes. Store the
  concatenated frames in `<name>.zst` in the same order. Verify each frame,
  bound decompression to the signed decoded size and check its decoded hash.

Require valid HTTP 206 and matching byte intervals for range responses.
Discard unusable partial state before a full fallback and respect the
host's transfer budget and approval. A valid feed alone never establishes
that a package is authentic under OS policy or safe to execute.

### Target compatibility

Windows accepts `.exe` or `.msix` installers. Linux accepts `.AppImage`,
`.deb` or `.rpm`. Match extension case. Mobile executable delivery remains
with the platform stores. For an opted-in module, require matching ABI and
any specified baseline. Use `.evc` for code or `.overlay` for resources.
An overlay always needs a baseline. Module size is at most 33,554,432 bytes.
Use the compatible native path when a module cannot be selected.

The `sparkle` flag delegates to a separately configured [Sparkle
appcast](../MIGRATION.md), which uses its own XML, trust settings and
version checks. A kit signature does not authenticate that XML.

The experimental `.aot` artifact needs positive sequence, ABI, baseline
and a native fallback. It cannot coexist with a module or use a range
map. Its size cap is 128 MiB plus 256 bytes for Sparkle or 4,161 bytes
for other desktop targets. The [runner protocol](../AOT.md) independently
verifies the patch against the installed image and runner key. The kit
feed signs the transport descriptor only. The [portable launcher](portable.md)
uses another, detached inventory signature over an extracted tree.

## State and recovery

Scope local policy to the app, channel and target. Check any host minimum
sequence before storing a new policy. For a positive sequence, retain the
exact verified envelope durably before returning an offer, even when the
release is paused or withdrawn. A lower sequence, a changed wire string
at the same sequence, or removal of any prior revocation fails closed.
Sequence 0 offers no durable replay floor. Never downgrade to it after
a positive sequence. A trusted key rotation must respect existing policy.
Upgrade the installed trust set separately before retiring the old signer.

Exclude withdrawn versions, versions at or below the confirmed floor,
older versions than a staged update, and installations with a persistent
cohort number (0–99) greater than or equal to the rollout. Apply optional
skip preferences except for manual checks or mandatory releases. Verify
eligibility again before activation. Keep the last working installation
available on network, format, signature, integrity or storage failure.
A valid withdrawal is a policy update even when there is no offer.

## Mandatory extensions and migration

Version `0.3.0-dev.4` rejects a present `requiredFeatures` unless it is an empty
array. **The three earlier previews ignore that member.** A new field alone
cannot keep older clients from acting on a release. Continue publishing
compatible policies at the old URL. Deliver a supported, signed native
upgrade that understands the next format, pinned keys and separate
endpoint. Preserve prior withdrawals and the host sequence floor. Keep
older immutable assets for old clients. Give an incompatible protocol
a different signature domain. The corpus's hypothetical v2 prefix is
a rejection test only. No v2 implementation is implied.

## Reproduce the compatibility checks

```sh
node tool/feed_v1.mjs
fvm flutter test --no-pub test/feed_v1_test.dart test/manifest_test.dart
python3 tool/verify_preview.py --offline
```

The first command uses Node's standard library, independently of the Dart
package. Its intentionally narrow reader accepts the corpus's stable
`demo` Linux x64 installer profile with full or fixed-block transfer.
It tests envelope verification and structure only. It never stages a
file or chooses an update. The Flutter tests also replay a withdrawal
and an altered outer envelope across restarts. The Python harness resolves
the actual cached pub.dev releases one at a time and runs the identical
corpus and an eight-step update/recovery drill. Omit `--offline` when
provisioning the cache. The `accept` column in the fixture applies to the
checkout, `dev.4` and the independent reader. The `legacy` column applies to
`dev.1` through `dev.3`.
Acceptance means a structurally valid signed policy, including withdrawal.

To intentionally replace the disposable test data, run
`node tool/feed_v1.mjs --regenerate`. It creates a fresh ephemeral key,
writes only public examples and reruns the independent reader. Review
all differences and rerun every client before accepting a new corpus.
