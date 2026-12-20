# Desktop lifecycle hooks

Use `HostLifecycle` from `flutter_update_kit.dart` to connect a host's
transaction log and saved state to its update workflow. This is an opt-in
API in the working tree based on `67638a2`. Each installation and user
profile needs a separate private directory outside executable trees. For
supervised trials keep the marker inside the copied profile so a failed
trial cannot change the original marker.

```dart
final hooks = HostLifecycle(
  directory: profile,
  timeout: const Duration(seconds: 10),
  onEvent: (event) async {
    switch (event.phase) {
      case HostPhase.beforeUpdate:
      case HostPhase.beforeUninstall:
        return saveDraftsAndCloseConnections();
      case HostPhase.restart:
        return canRelaunch();
      case HostPhase.firstRun:
      case HostPhase.afterUpdate:
        return finishProfileTransaction(event.previous, event.version);
      case HostPhase.failure:
      case HostPhase.rollback:
        showRecoveryStatus(event.phase, event.version);
        return true;
    }
  },
);

await hooks.confirmHealthy(installedVersion);
final updater = AutoUpdater(
  kit,
  lifecycle: hooks,
  autoDownload: false,
  prepareToQuit: finalExitGuard,
  quit: requestExit,
);
```

Call `confirmHealthy` after verifying the running installation, mounting
the app and restoring services. Read the version from the running build,
never from a feed or a pending installer. Pass the same hooks to
`FlutterUpdateKit.initialize` or to `AutoUpdater` wrapped by
`InstallerDriver` for a custom `PlatformUpdates.withDriver` session.

| Source | Order and effect |
|---|---|
| Explicit installer approval | Check staged release identity, call `beforeUpdate`, call `restart` if relaunch was requested, run the existing save guard, revalidate and hand off, then call `quit`. A launch request cannot prove completion. |
| Install on ordinary exit | Call `beforeUpdate` and the guard. Leave relaunch and exit to the host. A veto or cancellation preserves the staged installer. A handoff exception emits `failure` and propagates the original error. |
| Running app | The first healthy version triggers `firstRun`. A subsequent version change triggers `afterUpdate`. Reopening the same healthy version performs neither. |
| `BundleSupervisor(lifecycle: hooks, ...)` | A rejected or interrupted candidate reports `failure`. A committed reversion reports `rollback` even on manual recovery. Notifications describe the selection. The child still needs to signal readiness and pass probation. |
| Host removal | Call `await hooks.beforeUninstall(installedVersion)` in the host's own removal flow. An independent OS uninstall may bypass the app entirely. |

The default timeout is 15 seconds per hook. Return false to veto preparation
or host removal. Treat exceptions and timeouts as failed approval. Await a
fresh user decision before retrying. A deadline cannot stop native work or
terminate the application. The same instance rejects overlapping callbacks
until the outstanding future settles. Keep hooks asynchronous, avoid
reentrant updater calls and use one owner isolate per process. Failure and
rollback observers are best effort. Their errors or vetoes cannot block recovery.

Startup uses a nonblocking storage lock and an atomically replaced marker.
The new version is recorded as pending before calling the host. If it throws,
times out, returns false or the process crashes, subsequent launches raise
`InterruptedHostHook`. After the outstanding work has stopped, check the
host's transaction log. Call `hooks.resolve(version, completed: true)` if
the work committed. Choose `completed: false` only after reverting the
changes and verifying a retry is safe. Keep irreversible work in a durable,
idempotent transaction. A marker cannot guarantee exactly-once effects in
another database. Preserve the profile for repair when the marker is damaged.

These hooks run in native Dart hosts. Store-managed updates, browser reloads
and Sparkle have separate consent and shutdown models. See
[the lifecycle tests](../test/host_lifecycle_test.dart) and the
[disposable Getman pilot](../.github/probes/getman.dart.in) for recovery
and vault rotation examples.

## Rehearsal on 20 December 2026

The macOS run used Getman `dacd399ea10b38f95d65a242a30219a690e7b43f`
and these changes on top of kit `67638a2`, with Flutter 3.50.3. A disposable
checkout used the [CI fixture](../.github/probes/getman.dart.in) and
[temporary vault](../.github/probes/getman_vault.dart.in). Two sandboxed
release builds shared an isolated bundle identifier. The second added the
version parser change from the [Getman workflow](../.github/workflows/getman.yml).
The macOS variant used two temporary directories inside its sandbox and
copied the original profile for the migration.

| Launch | Observed result |
|---|---|
| Base, seed | First run wrote the original saved request and draft. |
| New build, migrate | Read the original tab, edited both records and rotated the vault from the after-update callback. |
| New build, reopen | Read both migrated values with the rotated vault. |
| New build, fail | Saved both edited values and exited with code 17. |
| Base, recover | Opened the original vault and read the original tab, request and draft. |
| New build, inspect | Read both edited values from the retained profile. |

Each process called `confirmHealthy` twice. Only seed and migrate ran the
callback, once each. Profile selection in this local rehearsal was manual.
The separate supervisor test used real shell children, a failed trial and
an automatic fallback. The rehearsal used local signing and private test
data. Production installation and distribution trust require separate tests.
