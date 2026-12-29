## 0.3.0-dev.6

* Keep recent downloads during cache cleanup. Pass `modifiedBefore` to
  `downloadCacheUsage` and `clearDownloadCache` to select older files.
  A partial download and its validator stay together.
* Compute the full artifact digest while building fixed-block or FastCDC
  transfer maps in a worker isolate. Reuse the digest for single-range files.
* Preserve the original startup callback while a check is deferred. Resume
  overdue foreground checks as soon as the server's extended delay expires.
* Report progress stream errors through `UpdatePrompt.onError`. Require a
  fresh check if progress fails while the host saves work before handoff.

## 0.3.0-dev.5

* Check native package trust and space on the [actual installation volume](PLATFORMS.md)
  through `InstallerPreflight`. Rehearse failed staging and a failed profile
  copy on a [full disk image](doc/portable.md).
* Restore the exact selected signed installation from a prepared sibling
  directory after confirmation. Retain damaged files and existing profiles.
* Stage and promote on [private object storage](doc/providers.md#publish-with-private-read-access)
  with separate temporary GET and PUT grants. Rehearse on isolated MinIO.
* [Verify the published archive](CONTRIBUTING.md#verify-the-published-preview)
  against an approved Git revision. Check compatibility with all four previews.

## 0.3.0-dev.4

* Verify private desktop downloads and range responses with
  [`verify-remote --get-urls-stdin`](doc/providers.md#check-private-gets-before-rollout).
  Supply temporary read URLs separately from the public feed address.
* Reproduce a [Linux release](doc/rehearsal.md) on a second host, exercise
  native Sparkle relaunch and check signed MSIX upgrades in the
  [desktop test matrix](doc/exports.md#evidence-by-format).
* Measure [macOS editor startup and delta sizes](doc/comparison.md) with
  auto_updater and Velopack. Exercise [Getman recovery](AOT.md#run-the-getman-desktop-pilot)
  through a signed loopback feed and a compiled launcher.
* Resume optional check schedules across launches and review an immutable
  copy of local diagnostics. Add [host lifecycle events](doc/lifecycle.md)
  and [optional WinSparkle integration](doc/winsparkle.md).
* Share verified chunks across independently locked installations. Exercise
  removable sources and [portable trial recovery](doc/portable.md).
  Stop before reopening an old profile if the activation journal is lost
  after migration.
* Configure packaging, public policy, Windows prerequisites, shortcuts and
  Sparkle checks through [project files](doc/project.md). Export prebuilt
  desktop, web and store artifacts. See [tested formats](doc/exports.md).
* Discover GitHub, GitLab and Gitea baselines, stage conditional object writes
  and check the promoted feed with `verify-remote --live --json`.
  [Provider contracts](doc/providers.md) use local doubles.
* Document the [v1 feed](doc/feed-v1.md) with a Node reader and three
  previous clients. Unknown required features fail on current clients.
  Keep older clients on compatible feeds.
* Bound signed AOT patch bytes before download and native staging with
  `maxAotPatchBytes`, including retained prefixes. See [measurements](doc/aot-limits.md).
* Publish [transfer](doc/transfer-study.md), [startup](doc/getman-startup.md),
  [runtime](doc/runtime-study.md) and [Rust](doc/rust-study.md) measurements.
  The experiments add no mandatory native library.

## 0.3.0-dev.3

* Use `verify-remote` to authenticate staged HTTPS assets and check byte
  ranges before promoting a static feed.
* Rotate the signing key of an existing static publication with an explicit
  `--previous-public-key`. Client trust still requires a host update.
* Point shared platform types to their canonical API documentation.

## 0.3.0-dev.2

This preview adds desktop packaging and offline distribution, improves
recovery and differential downloads, and expands the Flutter setup API.
Review the [migration guide](MIGRATION.md) before upgrading. Desktop AOT
patching is experimental. Mobile executable updates use the stores.

* Adjust installer map ranking with `mapRequestCostBytes` or opt out
  of publishing installer maps with `disableInstallerMap`.

* Inspect the first local observation of the current signed policy with
  `policyObservation()`, including whether the source was offline.

* Fetch an older signed installer for differential builds with
  `fetch-previous`. Recheck content-addressed cache entries before reuse.

* Read signed offline releases with `UpdateKit(offlineDirectory: ...)`.
  Reuse local blocks and verify the staged installer in private storage.

* Version staged filenames and export signed releases through the local,
  static directory or GitHub draft provider. Static promotion checks
  destination assets before switching the feed.

* Prepare a signed macOS appcast with `release macos`. Check an existing
  Sparkle delta and both Flutter bundles with `verify-sparkle`.

* Generate per-user Inno Setup and NSIS releases for Windows x64. Select the
  installer profile locally when binding a bundled desktop configuration.

* Package a Linux Flutter bundle into a type 2 AppImage with the
  `release` command, local tools and a signed update manifest.

* Opt into per-app storage ownership with `exclusiveStorage`. Contending
  processes receive `UpdateStorageBusy` before network or installer access.

* Initialize a static desktop project with `init`, inspect local inputs
  with `doctor --json` and opt into a signed HTTP range check with `--probe`.

* Configure Windows and Linux release inputs in `update_kit.yaml`, generate
  a public asset with `runtime-config` and inspect it with `check-bundle`.

* Track release checks, transfer progress, desktop speed and pending restart
  with `PlatformUpdates.status` and `statuses`. Change the headless interval
  with `setCheckInterval` and opt into timestamp persistence with `CheckHistory`.

* Use `UpdateKitProvider` or `FlutterUpdateKit.setup` from `setup.dart`
  for optional checks after the first Flutter frame.

* Display both installation checks in a localized `LauncherRecoveryPanel`
  from an independent Flutter launcher, with optional host repair options.

* Diagnose both installations even with an unreadable journal using
  `BundleSupervisor.inspectInstallations` or `launch --check-installations`.

* Fetch adjacent Zstandard frames in a single range of up to 4 MiB.
  Keep per-frame integrity checks, transfer budgets and size estimates.

* Inspect Windows MSIX name, version, architecture and declared publisher
  using `msixPackageIdentity` before opening App Installer.

* Compare package metadata with the signed release version at installer
  handoff using the optional `verifyPackage` policy.

* Wait for pending platform operations at shutdown with `PlatformUpdates.close()`.

* Coalesce reentrant platform checks and approvals, and reject conflicting
  simultaneous flexible and immediate requests.

* Inspect active, previous and retained profile sizes under the launcher
  lock with `BundleSupervisor.listProfiles()` or `launch --list-profiles`.

* Separate Windows and Linux download and restart decisions in the shared
  API with `PlatformUpdates.stage` and `UpdatePrompt.separateDownload`.

* Check local DEB and RPM names, versions and architectures during
  installer approval with `linuxPackageIdentity` in `preflight.dart`.

* Await storage cleanup with `UpdateKit.close()` or desktop session
  `close()`. Repeated shutdown requests wait for the same active operation.

* Opt into `confirmLargerDownload` on signed desktop feeds to obtain fresh
  consent before switching from an estimated patch to the full installer.
  Use `useDifferential: false` to skip local reconstruction on a retry.

* Bound both StoreKit loading and UIKit presentation, resolve the pending
  request on engine detach and ignore duplicate or late completions.

* Present and confirm a verified module or data overlay under one lock
  with `activateModule` and `activateAssets`. Restore host state if a live
  presentation or confirmation fails.

* Share `maxTransferBytes` between an interrupted patch and its approved
  installer fallback. Support direct AOT patch allowances on all desktops.

* Add `checkOnly` to review offers on automatic sessions. Show transfer
  limit errors in UpdatePanel and report the safe byte counts in diagnostics.

* Set `maxAutoDownloadBytes` to defer larger automatic downloads while
  retaining manual approval and local reconstruction.

* Limit planned payload GETs with `maxTransferBytes` on `kit.download`,
  accounting for simultaneous ranges, retries and full-file fallback.

* Show the estimated transfer and full installer size before desktop
  approval with `previewDownload`. Include English and Portuguese labels.

* Choose fixed blocks, FastCDC or a full installer with `autoMapFrom`
  when building or signing. Combine with `zstdPath` in `build` to consider
  compressed frames. Include the choice in AOT cost comparisons.

* Locate a previously staged installer automatically across Windows and
  Linux upgrades with `reusePreviousInstaller`. Explicit paths win.

* Opt into `preferSmallerTransfer` on `stageAotOrFallback` to compare
  remaining patch and installer bytes before requesting native consent.

* Preview remaining bytes and requests with `kit.estimateDownload` for
  eligible modules and installers, including paused and cached downloads.

* Localize the disabled retry action in UpdatePrompt while the server
  requests a delay, including after a pause and resume.

* Compare a signed code patch against a differential installer automatically
  with `aotBuild.previousInstaller` in the publisher configuration.

* Estimate installer body bytes and GET counts from an optional previous
  file using the client's fixed blocks and FastCDC transfer rules.

* Release a cancelled AOT fallback immediately while a host prompt is
  pending. Ignore late answers and errors from the old prompt.

* Show localizable disk and network failures in UpdatePanel. Disable
  repeated checks during server cooldowns without issuing extra requests.

* Reuse verified, immutable Windows and Linux AOT candidates on request
  without another full tree copy. Retain the separate staging default.

* Refresh deferred desktop offers at the signed deadline before showing
  a required prompt, including when periodic polling is disabled.

* Recheck Play resume state before dispatch so a flexible approval cannot
  turn into a full-screen update while Play refreshes the same version.

* Report a single current event for Sparkle checks with no update.

* Preview migration space under the launcher lock before copying a
  selected profile or starting either process.

* Bind Sparkle install requests to the ready session and channel across
  asynchronous saves, including replacement by the same build.

* Add an optional macOS AOT disk reserve at staging and launch. Write
  synchronized receipts without concatenating a second full code image.

* Withdraw pending mobile store requests on focus loss and abort an iOS
  metadata refresh that outlives the approving foreground session.
* Tie Sparkle answers to the information cycle that requested them while
  preserving event delivery for older hosts.

* Let Back and Escape defer an optional prompt while retaining the host
  route. Keep mandatory prompts and pending saves protected.

* Honor HTTP retry deadlines for App Store and browser metadata and
  account for server clock differences on all HTTP update clients.

* Configure retry, concurrency and timeout limits on both desktop feed
  adapters. UpdatePrompt respects server cooldowns when scheduling checks.

* Report the operation and disk estimates on preflight failure. Write
  directly to a fresh runner image and restore Unix permissions afterwards.
  Avoid caching ranges that would be evicted during the same transfer.

* Honor immediate cancellation and allow offer listeners to stop automatic
  transfers before invoking Sparkle or consulting the host download policy.

* Expose HTTP status and retry deadlines through UpdateHttpException.
  Distinguish local cooldowns from network responses in diagnostics.
  Defer polling until the first available feed origin can be used.
  Reject malformed runner metadata before allocating a trial slot.

* Add optional online AOT release checks before transfer and staging.
  Budget only missing patch bytes on a validated resume.

* Stream Windows and Linux AOT reconstruction into the trial slot with
  bounded source and output windows. Retain full bundle verification.

* Respect GitHub quota reset times and expose the primary feed's
  retry deadline. Stop superseded schedules before starting a transfer.

* Let the desktop host defer automatic transfers with a bounded,
  cancellable policy callback while retaining explicit downloads.

* Allow explicit desktop installation without requesting relaunch.
  Reject conflicting exit requests while the save decision is pending.

* Add the host-selected Windows EXE profile to DesktopFeed and
  GitHubDesktopFeed. Interactive installation remains the default.

* Restore the restart action after checking an intact staged installer.
  Revalidate the exact signed release and recover from a damaged payload.

* Verify Sparkle ZIP layouts, build identity, permissions and signed feed
  requirements. Check code signatures again after reconstructing a delta
  during macOS packaging.

* Skip unavailable Play start modes. Offer restart on foreground after a
  deferred flexible download finishes, even if its ready event was missed.

* Show determinate progress in the accessible update prompt. Add desktop
  transfer details and a custom formatter to UpdatePanel. Keep late results
  from a previous controller out of a replacement panel.

* Preserve byte and speed counters on pause and completion. Count discarded
  ranges and compressed frames consumed before a full transfer.

* Cancel outstanding FastCDC requests when a parallel range fails.
  Preserve the original failure and wait for cleanup before retrying.

* Restore the resume action and saved byte count after a fresh desktop
  check, including after process restart. Clear it with the download cache.

* Pin a minimum signed release sequence in the host for initial checks,
  signing-key changes and activation of pending updates.

* Use `GitHubDesktopFeed` for signed public or private releases with
  `PlatformUpdates`. Both desktop feed types support per-request bearer
  credentials and host-managed rotation of signing keys.

* Verify large transfer chunks off the calling isolate. Reuse each cache
  verification within its own attempt and repair a changed seed by range.

* Account for partial bytes in download space checks and recheck the full
  file budget when a server refuses resumption.
* Defer a macOS AOT trial on resource pressure during preparation.
  Commit the trial journal before loading code.

* Add desktop schedule controls and wait for automatic downloads before
  starting a new check interval. Filter user cancellations from onError.
* Redact bearer-provider and authenticated transport failures.

* Verify large cached modules and decode large resource overlays off the
  UI isolate. Preserve pending trials on cancellation and keep malformed
  resource content out of error messages.

* Pause eligible desktop downloads from `UpdatePanel` and `UpdatePrompt`
  and resume verified partial files after a restart. Expose the same
  capability on `PlatformUpdates`, `AutoUpdater` and `UpdateKit`.

* Bind each Google Play result to its original request using the native
  task API. Ignore stale results after an activity or engine replacement.

* Compare the App Store minimum OS with the device version before showing
  an offer and again before opening StoreKit.

* Fit large signed envelopes and withdrawal lists by falling back to a
  complete installer when optional range metadata exceeds the wire limit.

* Expose Zstandard decoding on `DesktopFeed`, stop decoders on cancellation
  and clean failed publisher sidecars without replacing existing files.

* Preview whole-app rollback with `--check-rollback` or `previewRollback`.
  Retain the selected profile on transient installation reads. Clean up
  unused migration copies after a failed trial journal write.

* Cancel large seed scans, digest checks and AOT reads between blocks,
  closing files before cleanup. Preserve interrupted downloads across
  unrelated journal updates.

* Add request-scoped private bucket URLs via `presign` and `BucketFeed.r2Api`.
  Redact GitHub release listings and temporary redirect URLs in errors.
* Show local withdrawals in `RecoveryPanel` using `recoverySnapshot()`.

* Preserve a configurable disk reserve for downloads, AOT staging and
  installer handoff. Limit optional chunk writes when space runs low.
  Use the correct resume validator after switching mirrors.

* Measure and clear interrupted transfers with `downloadCacheUsage()` and
  `clearDownloadCache()`. Shared chunks are opt-in.

* Sign cumulative withdrawals with `withdraw` and inspect local policy
  with `revokedVersions()`. Preserve healthy modules and policy copies
  across transient storage errors before decoder entry.

* Add an offline `publish --dry-run` report. Verify the manifest and all
  staged files even when the example workflow has draft creation disabled.

* Expose previous installer reuse, FastCDC cache size and trusted HTTPS
  mirrors on `DesktopFeed`. Retry a damaged partial or reconstructed
  download once from byte zero and verify the complete file again.

* Expire stalled Play metadata requests after 30 seconds and keep StoreKit
  presentation tied to the original controller, window and scene.

* Recheck the signed installer offer online before transfer and handoff
  by default for `DesktopFeed`. Use `recheckInstallers: false` for offline
  handoff. The low-level `UpdateKit` keeps its offline default.
* Retain launcher ownership after confirmation write failures until the
  app exits. Exercise the compiled CLI under contention and Linux rollback.

* Reject malformed store and browser metadata. Recheck displayed iOS
  notes on consent and accept numeric web builds in semantic versions.

* Add `stageAotOrFallback` for opt-in native fallback with a separate
  approval and signed feed checks on both sides of that decision.

* Add offline recovery controls in English and Brazilian Portuguese.
  Show code-only staging separately and hide discarded offers.
* Restore the previous verified launcher slot and profile with
  `--rollback-confirmed`. Bound stdout handling even for binary logs.

* Withdraw pending store requests on disposal. Recheck the original iOS
  scene before opening StoreKit and bound the product load. Keep an active
  Play flow through rotation and ignore late results from cancelled lookups.

* Distinguish Sparkle builds with the same version, display bounded plain
  text notes and expose the critical flag to host policy.
* Require a new foreground action if the app pauses during a save.
* Exercise real Linux package associations in an isolated virtual desktop
  and add a Windows SDK probe for publisher trust and unsigned MSIX refusal.

* Test upgrade, interrupted trial, rollback and withdrawal across fresh
  processes using the hosted preview and the local checkout.
* Bind installer and recovery approval to the signed release fields, including
  changes after saving. Pass the displayed release to `quitAndInstall(expected: …)`.
* Validate feed field types and activation journals before using them.
  Preserve previous data on malformed journals and replace temporary metadata
  safely after an interrupted write.
* Cancel stalled response streams, restart downloads with unreadable resume
  records and share concurrent rollout assignment within the app isolate.
* Share repeated FastCDC ranges within a transfer, including concurrent
  downloads, with a bounded reuse window and matching request cost model.
* Stream file verification on macOS and preserve confirmed code when
  loading fails because of temporary disk, memory or file handle limits.
* Stop a cancelled private feed check before it can use a late credential.
* Match AOT blocks across single-byte shifts, verify runner permissions,
  preflight disk space and reconstruct Windows and Linux patches in an isolate.
* Preflight profile copies, preserve retry eligibility after disk failures
  and reject damaged launcher records before selecting a child process.
* Recheck the App Store product before opening it and abort browser and
  storefront metadata requests on disposal or deadline.
* Report Play update age and restore progress after resume, while keeping
  the immediate flow available after an interrupted download.
* Recover signed deployment policy from either local copy and block trials
  when the required signed policy is unavailable.
* Stage signed CLI output in a temporary sibling before finalizing a build.
  Exercise key separation, failed builds and native fallback offline in CI.
* Add opt-in paginated GitHub release selection and cancellable server
  backoff for busy feeds and downloads.
* Add foreground scheduling, desktop installer progress and download
  cancellation to the cross-platform prompt.
* Verify the private runtime dependency graph and use it for the Wasm demo.
* Add adaptive AOT transfer with relocated blocks, independent runner and
  feed signing keys, measured native fallback and signed delivery checks.
* Retain the last good macOS image, expose loader status and allow rollback.
* Add offline recovery snapshots, explicit module rollback and staged
  withdrawal. Check for revocation and changed bytes before confirmation.
* Generate typed service adapters for named functions with per-method boot
  probes, contract-aware planning and compiled fallback methods.
* Pin user consent to a checked offer, recheck browser and Play versions,
  and support localized prompts with Play progress and recovery after errors.
* Add Windows certificate pinning and free space checks to DesktopFeed and
  revalidate the installer after host callbacks.

## 0.3.0-dev.1

Development preview. See MIGRATION.md before enabling automatic deployment.

* Add PlatformUpdates and UpdatePrompt with Kotlin Play In-App Updates,
  Swift StoreKit, same-origin browser reloads and desktop handoff.
* Add typed data-only flags, a runtime export and a six-platform example.
* Package verified code-only slots for Windows and Linux experiments.
* Pilot stock-engine macOS AOT patches with an offline signer, opt-in runner,
  pre-launch verification, health confirmation and offline rollback.
* Add external supervised launch, profile copies and startup probation.
* Add content-defined installer maps, verified chunk reuse, parallel requests
  and optional bounded Zstandard frames.
* Follow supported imports in the release planner and generate typed Dart
  service adapters with AOT fallbacks.
* Add sequenced release policies, promotion, health gates and mirror fallback.
* Add the desktop session API, optional controls and a signed offline demo.

## 0.2.0-dev.1

* Add signed whole-bundle supervision and recovery, baseline-aware packaging,
  asset overlays, isolated screens, private feeds and overlapping trust keys.
* Add mandatory release metadata and desktop package manager handoff.

## 0.1.0-dev.1

* Initial signed desktop updater, Sparkle support and restartable modules.
