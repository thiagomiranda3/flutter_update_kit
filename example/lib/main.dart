// Cross-platform visual demo. Use --dart-define=LIVE_UPDATES=true in a configured host.
import 'dart:async';
import 'dart:ui' show AppExitType;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'package:flutter_update_kit/setup.dart';

const live = bool.fromEnvironment('LIVE_UPDATES');
const installed = String.fromEnvironment(
  'APP_VERSION',
  defaultValue: '1.0.0+1',
);

void main() => runApp(const App());

class _Preview extends PlatformDriver {
  bool applied = false;
  @override
  Future<PlatformOffer?> check() async => applied
      ? null
      : const PlatformOffer(
          '1.1.0',
          notes: 'Background downloads, clearer progress and offline recovery.',
        );
  @override
  Future<bool> apply(PlatformOffer offer, {required bool immediate}) async {
    applied = true;
    return true;
  }
}

class App extends StatelessWidget {
  final bool useProvider;
  const App({
    super.key,
    this.useProvider = const bool.fromEnvironment('UPDATE_PROVIDER'),
  });
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'Flutter Update Kit',
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff174fdf)),
      scaffoldBackgroundColor: const Color(0xfff2f5fa),
    ),
    home: useProvider ? const _PromptExample() : const Console(),
  );
}

const _minutes = int.fromEnvironment('UPDATE_CHECK_MINUTES');
const _poll = _minutes > 0 ? Duration(minutes: _minutes) : null;
const _country = String.fromEnvironment('COUNTRY', defaultValue: 'BR');

PlatformUpdates? _preview() =>
    live ? null : PlatformUpdates.withDriver(_Preview());

DesktopFeed? _desktop() {
  const feed = String.fromEnvironment('FEED');
  const previous = String.fromEnvironment('PREVIOUS_INSTALLER');
  if (!live || feed.isEmpty) return null;
  return DesktopFeed(
    url: Uri.parse(feed),
    app: const String.fromEnvironment('APP_ID'),
    channel: const String.fromEnvironment(
      'UPDATE_CHANNEL',
      defaultValue: 'stable',
    ),
    publicKey: const String.fromEnvironment('PUBLIC_KEY'),
    directory: const String.fromEnvironment('STORAGE'),
    target: const String.fromEnvironment('TARGET'),
    previousInstaller: previous.isEmpty ? null : previous,
    previewDownload: const bool.fromEnvironment('PREVIEW_DOWNLOAD'),
    confirmLargerDownload: const bool.fromEnvironment(
      'CONFIRM_LARGER_DOWNLOAD',
    ),
    reusePreviousInstaller: const bool.fromEnvironment(
      'REUSE_PREVIOUS_INSTALLER',
    ),
    cacheBytes: const int.fromEnvironment('UPDATE_CACHE_BYTES'),
    prepareToQuit: () async => true,
    quit: () async {
      await WidgetsBinding.instance.exitApplication(AppExitType.cancelable);
    },
  );
}

// The provider owns this session and handles the first check and consent.
class _PromptExample extends StatefulWidget {
  const _PromptExample();

  @override
  State<_PromptExample> createState() => _PromptExampleState();
}

class _PromptExampleState extends State<_PromptExample> {
  late final session = _preview();
  late final desktop = _desktop();

  @override
  Widget build(BuildContext context) => UpdateKitProvider(
    version: installed,
    country: _country,
    desktop: desktop,
    updates: session,
    checkInterval: _poll,
    child: Scaffold(
      appBar: AppBar(title: const Text('Flutter Update Kit')),
      body: const SafeArea(child: Center(child: Text('Ready to work'))),
    ),
  );
}

class Console extends StatefulWidget {
  const Console({super.key});
  @override
  State<Console> createState() => _ConsoleState();
}

class _ConsoleState extends State<Console> {
  late final PlatformUpdates updates;
  PlatformOffer? offer;
  String state = 'Checking';
  String version = installed;
  bool busy = false;
  String? error;
  StreamSubscription<StoreProgress>? subscription;
  bool refresh = false;
  double? fraction;
  @override
  void initState() {
    super.initState();
    busy = true;
    updates = FlutterUpdateKit.setup(
      version: installed,
      country: _country,
      desktop: _desktop(),
      updates: _preview(),
      checkInterval: _poll,
      onChecked: (value) {
        _show(value);
        _finish();
      },
      onError: (error) {
        _failed(error);
        _finish();
      },
    );
    subscription = updates.progress.listen((e) {
      if (e.phase == 'downloading' && mounted) {
        setState(() {
          state = 'Downloading';
          fraction = e.total == 0 ? null : e.bytes / e.total;
        });
      } else if (['ready', 'cancelled', 'failed'].contains(e.phase)) {
        if (busy) {
          refresh = true;
        } else {
          unawaited(_run());
        }
      }
    });
  }

  void _show(PlatformOffer? next) {
    if (!mounted) return;
    setState(() {
      error = null;
      offer = next;
      state = next == null
          ? 'Up to date'
          : next.phase == 'ready'
          ? 'Ready to install'
          : 'Update available';
    });
  }

  void _failed(Object failure) {
    if (!mounted) return;
    setState(() {
      error = 'The update service could not complete this operation. Please try again.';
      offer = null;
      state = 'Check failed';
    });
  }

  void _finish() {
    if (!mounted) return;
    setState(() => busy = false);
    if (refresh) {
      refresh = false;
      unawaited(_run());
    }
  }

  Future<void> _run({bool apply = false}) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
      fraction = null;
    });
    try {
      if (apply) {
        final accepted = await updates.apply(expected: offer);
        if (!mounted) return;
        if (accepted && !live) version = offer!.version;
        if (accepted && live) {
          setState(() {
            offer = null;
            state = 'Request sent';
          });
          return;
        }
      }
      _show(await updates.check());
    } on Object catch (e) {
      _failed(e);
    } finally {
      _finish();
    }
  }

  @override
  void dispose() {
    unawaited(subscription?.cancel());
    updates.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const ink = Color(0xff112442);
    const blue = Color(0xff1855db);
    final next = offer;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 500),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Row(
                    children: [
                      FlutterLogo(size: 30),
                      SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Flutter Update Kit',
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 21,
                            color: ink,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 22),
                  Container(
                    padding: const EdgeInsets.all(26),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(22),
                      color: ink,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              next != null
                                  ? Icons.downloading_rounded
                                  : Icons.task_alt_rounded,
                              color: const Color(0xff79ebd7),
                              size: 34,
                            ),
                            const Spacer(),
                            Text(
                              live
                                  ? 'LIVE  /  STORE OR FEED'
                                  : 'LOCAL  /  DEMO',
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: Color(0xffa9c5ef),
                                letterSpacing: 1.4,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 24),
                        Text(
                          state,
                          style: const TextStyle(
                            fontSize: 29,
                            height: 1.15,
                            letterSpacing: -.6,
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          next == null
                              ? 'Installed  $version'
                              : '$version    →    ${next.version}',
                          style: const TextStyle(
                            fontSize: 16,
                            color: Color(0xffcee0ff),
                          ),
                        ),
                        if (fraction != null) ...[
                          const SizedBox(height: 16),
                          LinearProgressIndicator(value: fraction),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.all(24),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: const Color(0xffe1e7f0)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          next != null ? 'Release notes' : 'Update status',
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                            color: ink,
                          ),
                        ),
                        const SizedBox(height: 9),
                        Text(
                          error ??
                              (next != null
                                  ? (next.notes.isEmpty
                                        ? 'Your store has a new release.'
                                        : next.notes)
                                  : live
                                  ? 'Check your current release with the distribution provider.'
                                  : 'This demo uses a local release. No installer or store is opened.'),
                          style: const TextStyle(
                            fontSize: 15,
                            height: 1.5,
                            color: Color(0xff425776),
                          ),
                        ),
                        if (next?.estimatedDownloadBytes
                            case final int bytes) ...[
                          const SizedBox(height: 10),
                          Text(
                            const UpdatePromptLabels().downloadSize(
                              bytes,
                              next!.totalBytes,
                            ),
                          ),
                        ],
                        const SizedBox(height: 22),
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: blue,
                            minimumSize: const Size(0, 50),
                          ),
                          onPressed: busy
                              ? null
                              : () => _run(apply: next != null),
                          icon: Icon(
                            next == null ? Icons.refresh : Icons.arrow_downward,
                          ),
                          label: Text(
                            next == null
                                ? 'Check again'
                                : next.requiresFullDownload
                                ? const UpdatePromptLabels().downloadFull
                                : live
                                ? 'Update'
                                : 'Simulate update',
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
