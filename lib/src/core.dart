// Desktop update protocol. The host controls the feed, trust anchor, user
// consent and when to restart. No downloaded text is used as a command.
/// Signed feeds, transfer progress, installation and module recovery for native apps.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';

import 'file_read.dart';
import 'github_releases.dart';
import 'response_body.dart';
import 'retry_after.dart';
import 'space.dart';
import 'storage_busy.dart';
import 'windows_installer.dart';

export 'github_releases.dart' show GitHubReleases;
export 'space.dart' show UpdateSpaceException, UpdateSpacePhase;
export 'storage_busy.dart' show UpdateStorageBusy;
export 'windows_installer.dart' show WindowsInstaller;

part 'local_files.dart';
part 'offline_source.dart';
part 'storage_owner.dart';
part 'manifest.dart';
part 'aot_feed.dart';
part 'updates.dart';
part 'recovery.dart';
part 'install.dart';
part 'installer_seed.dart';
part 'transfer.dart';
part 'transfer_estimate.dart';
part 'lifecycle.dart';
part 'host_lifecycle.dart';
part 'github.dart';
part 'private_assets.dart';
part 'chunks.dart';
part 'download_cache.dart';
part 'zstandard.dart';
