# Release review and maintenance

This is a maintainer review of preview `0.3.0-dev.4` and the follow-up
source changes through `2f73828`. Repeat it on the exact release candidate.
A production signing review and independent reproduction are still open.

## Where decisions are made

| Boundary | Decision and check | Work left for the publisher |
|---|---|---|
| App and update origin | The app selects the channel, target and trusted public keys. [Feed v1](feed-v1.md) binds artifacts to signed metadata. Persist the version floor and withdrawals across restarts. | Keep signing seeds off clients. Plan an overlapping key rotation before retiring an identity. Test stale mirrors and a disconnected client during withdrawal. |
| CI and object storage | The [publisher](providers.md#publish-with-private-read-access) reads back signed bytes and ranges. Conditional creation protects immutable names. A strong ETag guards the feed switch. | Scope grants by object and verb. Decide who can generate grants and promote. Check the real origin and caches, retain old payloads and rehearse revoking access. A timeout can follow a committed write. Inspect the feed before retry. |
| Staged file and native installer | The [desktop adapter](../PLATFORMS.md) can require publisher identity, exact package metadata and space at the destination. It rechecks the staged bytes after host callbacks. | Provide the native trust policy and expected package identity. Reserve space for extraction and backups. Confirm the installed identity and application state after handoff. Native installation can still fail. |
| Launcher and application | The [supervisor](../lib/supervisor.dart) verifies the complete signed tree and configured platform policy. Trials can use a private profile copy. The launcher owns selection and process lifetime. | Protect the launcher, journal, key, slots and profiles against other writers. Keep backups. A valid seal alone cannot establish runtime health. Preserve migrated data after rollback. |
| Mobile and web | [Store adapters](mobile-edits.md) ask the native platform to present updates. Browser builds use the web adapter. Mobile overlays are restricted to allowed data. | Check eligibility, cancellation, saved state and relaunch on real devices. Keep executable updates with the platform's distribution mechanism. |

## Operational checks

* For each release, review API changes, tool versions, dependency licenses,
  [client compatibility](../MIGRATION.md#verify-upgrades-and-rollback-against-the-published-preview)
  and test results on the intended hosts. Repeat the [release checklist](../CONTRIBUTING.md#release-checklist)
  after a change to the candidate. Record the Git revision, package digest
  and CI run IDs separately from the signing credentials.
* On a provider or key change, rehearse a failed stage and a recovery
  from a retained inventory. Keep the previous origin available until
  affected clients can use the replacement. Do not reset the signed floor
  to force a downgrade.
* Before changing installation locks, check [lock ordering](../MIGRATION.md#coordinate-multiple-desktop-processes).
  The portable launcher serializes slot selection before the supervisor.
  A supervised app can then own installation storage and acquire the shared
  chunk lock while transferring. Release storage before waiting on a new
  owner. Never remove a live lock file.
* During a two-slot outage, close the app and inspect the journal and
  both inventories. Repair the exact selection only after confirmation.
  If interrupted between renames, keep the retained copy, inspect again
  and renew approval. The [repair tests](../test/restore_installation_test.dart)
  model this state. Rehearse physical power loss separately. For an
  unknown selection, preserve the data and escalate to the application's
  maintainer. Never infer the active profile from modification dates.
* For a suspected disclosure, stop promotion, restrict the affected grant
  or identity, and follow the [private reporting route](../CONTRIBUTING.md#report-a-vulnerability-privately).
  Share redacted diagnostics. Preserve the exact signed inventory and
  the affected revision for investigation.
