# What a native change costs to distribute

On 20 December 2026, the fixed 2 MiB map had the lowest forecast cost for
the three fixtures below. The native change kept **29,360,128 of 32,034,656
bytes** reusable. It still required a complete verified package. The kit
refused a code-only patch when the Rust library changed.

## Run a local study

From this checkout (base `67638a2` plus DX-04 and DX-09) on macOS or Linux
with OpenSSL and Flutter 3.50.3, run the following commands. A fresh test CA
is trusted only by the loopback client. The tool signs disposable feeds,
verifies their inventories, transfers real bytes over HTTPS and reopens each
staged installer through the normal verifier. No package is launched.

```sh
fvm dart build cli --target=tool/transfer_study.dart --output=build/transfer-study
build/transfer-study/bundle/bin/transfer_study > report.json
```

With no arguments the benchmark generates deterministic public fixtures.
To use local data, pass a JSON filename as the only argument. All fields
are optional. Supply both native files together, with different contents.
Files must be regular files of 1 byte to 64 MiB each. Use copies suitable
for a disposable local HTTPS server. Source paths stay out of the report.

```json
{
  "reference": "fixtures/common.bin",
  "nativeV1": "fixtures/before.dylib",
  "nativeV3": "fixtures/after.dylib",
  "mode": "auto",
  "v1": 250,
  "v2": 750,
  "bytesPerSecond": 4194304,
  "latencyMs": 40,
  "egressPerGiB": 0,
  "storagePerGiB": 0,
  "per1000Requests": 0
}
```

Read `plans` alongside `transfers`. The source planner is conservative on
an exported binary tree. The opt-in runner planner compares the full tree
and signs a code patch only when the rest of the host matches. The upload
inventory shows actual files and lengths after verification, including the
native fallback when required. A separate compatible Dart rule compiled to
a 34,598-byte module and a 594-byte feed. Its trial can keep the confirmed
rule on failure. The one-byte change to the synthetic runner image in v2
produced a 1,557-byte signed candidate, a 3,338-byte feed and a complete
native fallback. A code trial requires restart. A host with a changed
native library needs approval for a full package and restart.

## Getman-derived fixture and measured results

The local study used an Apple M3 Max on macOS arm64 with Dart 3.14.3 AOT.
The inert Linux-format test payload concatenates a 1 MiB synthetic code
image, a read-only 30,684,304-byte Getman release App.framework image and
a 301,776-byte Rust library. The common image SHA-256 starts with
`16d7c91196cfe590`. The source checkout was Getman `80ee5e82`.
In temporary copies of its `native/getman_core/src`, the text chunk limit
changed from 4096 to 4095 for v3. Both copies were compiled using Rust
1.99.0 and `rustc --edition=2021 --crate-name getman_core --crate-type cdylib
-C lto -C panic=abort -C strip=symbols -O lib.rs`. Both libraries and
the original common image passed `codesign --verify --strict`. These are
local signatures. The concatenated payload is an inert byte fixture with
an AppImage filename. It cannot establish platform trust, application
startup or rollback in a distributed Getman build.

Each entry shows **payload body bytes / GETs**. The two adjacent upgrades
and the skipped release used the same host. Every ordinary forecast matched
the body and GET counters. The `retry` and `416` rows use the FastCDC
forecast in the third row. A 503 carries no body. The retry waits for the
client's backoff. A refused range triggers a verified full fetch.

| Transfer | 1 → 2 | 2 → 3 | 1 → 3 |
|---|---:|---:|---:|
| Full | 32,034,656 / 1 | 32,034,656 / 1 | 32,034,656 / 1 |
| Fixed blocks | 2,097,152 / 1 | 2,674,528 / 2 | 2,674,528 / 2 |
| FastCDC with prior file | 2,656,282 / 1 | 3,488,611 / 2 | 3,488,611 / 2 |
| FastCDC without seed or cache | 32,034,656 / 1 | 32,034,656 / 1 | 32,034,656 / 1 |
| Warm FastCDC cache, no seed | 2,656,282 / 1 | 3,488,611 / 2 | 3,488,611 / 2 |
| FastCDC plus 40 ms per request | 2,656,282 / 1 | 3,488,611 / 2 | 3,488,611 / 2 |
| FastCDC plus 503 retry | 2,656,282 / 2 | 3,488,611 / 3 | 3,488,611 / 3 |
| FastCDC plus 416 | 32,034,656 / 2 | 32,034,656 / 2 | 32,034,656 / 2 |

Each trial adds two manifest GETs. A full manifest cost 602 bytes, the
fixed one 2,046 and FastCDC 3,170 for v3. Headers, TLS overhead and the
initial warm cache fill are excluded. For 1 → 3, checks, estimation,
staging and verification took 1,055 ms with fixed blocks, 1,217 ms with
FastCDC, 944 ms with a warm cache and 1,507 ms with added latency. A
503 retry took 2,145 ms and a refused range 2,203 ms. These are individual
runs on a shared machine with one in-flight payload request. The latency
experiment delays responses and leaves bandwidth unrestricted. The whole
study used 54.20 s wall, 40.32 s user CPU, 13.81 s system CPU and
193,036,288 bytes peak RSS. Each staged installer occupies 32,034,656
bytes before journals and cache, and retaining a second seed needs another
copy. Reserve space separately before deployment.

The experimental chain has exactly two transfers and never activates v2.
It reuses only the verified intermediate as a seed. It cost **6,144,893
bytes and 3 GETs** plus four manifest checks versus **3,488,611 and 2**
plus two checks for direct FastCDC. Deleting the verified intermediate
between preview and the final transfer changed the forecast from 3,488,611
bytes to a full 32,034,656-byte transfer. The resulting v3 passed validation.
The per-file prototype rebuilt each changed file and matched its digest.
Including its estimated index, direct patch sizes were 1,168, 1,746 and
1,748 bytes respectively. These omit platform packaging and distribution
signatures. Neither per-file patches nor chains are enabled in the runtime.

## Forecast and limits

`forecast` chooses one publication for the entire supplied population,
assuming each client retains its prior installer. For 250 v1 and 750 v2
clients, fixed blocks upload 32,036,702 bytes once and serve 2,674,528,000
payload bytes plus 4,092,000 metadata bytes over 4,000 GETs. FastCDC costs
3,488,611,000 payload bytes with the same request count. A full download
uses 3,000 GETs but 32,034,656,000 payload bytes. Traffic for clients
without retained data should use the cold row instead.

- `auto` adds 16 KiB of cost per GET to expected body bytes.
- `size` minimizes total body bytes, including metadata.
- `speed` estimates serialized network seconds using throughput and latency.
  Check the measured local CPU and storage costs separately.
- `disabled` forces the full publication.

The optional price fields use one common currency. The estimate sums
egress, GETs and one storage billing period for the latest verified export.
It excludes provider-specific minimums, retained older releases, retries
and write requests. Prices default to zero. All modes are advisory for this
experiment. Production decisions still require native platform checks.

## Three complete Getman archives

On 20 December 2026 the transport study at `3f0870c` repeated the experiment
with three complete locally signed macOS release builds. **FastCDC was the
smallest direct transfer for these compressed archives**. The earlier fixed
block result applies to the inert concatenated fixture above. The 1 → 3 chain
required more payload bytes than downloading the whole target.

The [archive builder](../tool/getman_archives.py) used Getman
`dacd399ea10b38f95d65a242a30219a690e7b43f`, the disposable startup entry
point and a distinct bundle ID. The cached dependency substitution described
in [the startup study](getman-startup.md) applies here too. Version 2 accepted
a leading v in the Dart version parser. Version 3 additionally changed the
Rust text limit from 4096 to 4095. The packaged getman_core binary had the
same SHA-256 prefix `2b9f94d8bb70f026` in v1 and v2, then `ac48a4a8097729b2`
in v3. The ZIP sizes were 46,741,459, 46,741,918 and 46,741,931 bytes.

| Payload body bytes / GETs | 1 → 2 | 2 → 3 | 1 → 3 |
|---|---:|---:|---:|
| Full, fixed blocks or cold without a seed | 46,741,918 / 1 | 46,741,931 / 1 | 46,741,931 / 1 |
| FastCDC, previous ZIP or warm cache | 29,361,143 / 19 | 18,011,293 / 12 | 29,361,156 / 19 |
| FastCDC after one 503 | 29,361,143 / 20 | 18,011,293 / 13 | 29,361,156 / 20 |
| Ranges refused | 46,741,918 / 2 | 46,741,931 / 2 | 46,741,931 / 2 |

Two complete runs agreed on all 27 reported payload counts and predictions
per run. Each row additionally read two manifests. Timings in the second
run for 1 → 3 were 1,160 ms full, 1,890 ms FastCDC, 2,803 ms with an extra
40 ms per request and 1,172 ms with a warm cache. The two-hop limit cost
47,372,436 bytes and 31 payload GETs. Removing the verified intermediate
after preview recovered with one full GET. The default mix of 250 v1 and
750 v2 clients predicted 20,848,758,750 payload bytes and 7,588,000 metadata
bytes over 15,750 requests with FastCDC. The v3 upload was 46,745,725 bytes
including its manifest. The complete second run took 70.97 s wall, 59.74 s
user CPU and 24.79 s system CPU with 341,835,776 bytes peak RSS. These are
single-machine results with other tasks active.

The probe treats each ZIP as opaque installer bytes inside the existing
Linux transport fixture. It never runs an AppImage or feeds one to macOS.
It verifies the signed manifest and digest, extracts each recovered local
archive with ditto, checks its version and requires
`codesign --verify --deep --strict` before reusing a staged intermediate.
The payload timings exclude these independent macOS checks. All signatures
were ad hoc. This measures transport and signed bundle integrity. Sparkle
installation, Developer ID, notarization and distribution trust are separate.

Use only ZIPs you build yourself with the script. It requires the
[startup pilot environment](getman-startup.md) and Rust targets for both
macOS architectures. Start from the kit root and choose fresh output paths.

```sh
python3 -B tool/getman_archives.py ../getman build/getman-archives
printf '%s\n' '{"trustedMacArchives":"build/getman-archives"}' > build/getman-input.json
fvm dart build cli --target=tool/transfer_study.dart --output=build/getman-study
build/getman-study/bundle/bin/transfer_study build/getman-input.json > build/getman-result.json
```
