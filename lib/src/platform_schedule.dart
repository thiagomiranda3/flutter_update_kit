// One timer per session. The foreground prompt also owns consent and
// lifecycle policy, so a headless timer cannot run alongside it.
part of 'platform_session.dart';

void _validateInterval(Duration? interval) {
  if (interval != null && interval.inMilliseconds < 1) {
    throw ArgumentError.value(
      interval,
      'checkInterval',
      'Expected at least 1 ms',
    );
  }
}

extension _Schedule on PlatformUpdates {
  // Even a one-shot startup check can own a timer during a cooldown.
  void _requireUnscheduled() {
    if (_prompt || _interval != null || _waitingForFrame || _timer != null) {
      throw StateError('Session already scheduled');
    }
  }

  void _cancelTimer() {
    _timer?.cancel();
    _timer = null;
    _nextCheck = null;
  }

  void _arm(Duration minimum, void Function() run) {
    _cancelTimer();
    final wait = nextCheckDelay(minimum);
    _nextCheck = DateTime.now().toUtc().add(wait);
    _timer = Timer(wait, () {
      _cancelTimer();
      if (_disposed) return;
      // This deadline already included the saved retry delay. The live
      // driver's cooldown is sampled again by the timer owner.
      _resumeRetryAt = null;
      _resumeFrom = null;
      run();
    });
  }

  Duration _startupWait(Duration? interval) {
    final last = _resumeFrom;
    if (interval == null || last == null) return Duration.zero;
    final elapsed = DateTime.now().difference(last);
    if (elapsed.isNegative) return Duration.zero;
    return elapsed < interval ? interval - elapsed : Duration.zero;
  }

  void _schedule() {
    if (_disposed || _prompt || _waitingForFrame) return;
    _cancelTimer();
    final interval = _interval;
    if (interval == null || _checking != null || _applying != null) return;
    final remaining = _startupWait(interval);
    _arm(remaining > Duration.zero ? remaining : interval, _automaticCheck);
  }

  void _automaticCheck() {
    // A shared feed can acquire a longer deadline after the timer was set.
    final wait = nextCheckDelay(_startupWait(_interval));
    if (wait > Duration.zero && _checking == null) {
      _arm(wait, _automaticCheck);
      _notify();
      return;
    }
    unawaited(
      check().then<void>(
        (offer) {
          if (!_disposed) _onChecked?.call(offer);
        },
        onError: (Object error, StackTrace trace) {
          if (!_disposed) _onError?.call(error);
        },
      ),
    );
  }
}

/// Internal binding used only by the foreground prompt.
extension PromptSchedule on PlatformUpdates {
  /// Defer a mount or resume check only while a restored schedule is valid.
  bool deferPromptStartup(Duration? interval, void Function() run) {
    if (_disposed || _checking != null || _applying != null) return false;
    if (_resumeFrom == null && _resumeRetryAt == null) return false;
    final wait = nextCheckDelay(_startupWait(interval));
    if (wait == Duration.zero) return false;
    schedulePromptCheck(wait, run);
    return true;
  }

  /// Claim scheduling until the widget is detached.
  void attachPrompt() {
    _requireUnscheduled();
    _prompt = true;
  }

  /// End foreground scheduling without closing a caller-owned driver.
  void detachPrompt() {
    cancelPromptTimer();
    _prompt = false;
  }

  /// Cancel a foreground deadline when checking, saving or going inactive.
  void cancelPromptTimer() {
    if (_timer == null) return;
    _cancelTimer();
    _notify();
  }

  /// Record the next deadline including mandatory update and retry policy.
  void schedulePromptCheck(Duration interval, void Function() callback) {
    if (_disposed) return;
    _arm(interval, () {
      // The poll is already due. A shared driver can extend its cooldown
      // without restarting the entire polling interval.
      final remaining = nextCheckDelay();
      if (remaining > Duration.zero) {
        schedulePromptCheck(remaining, callback);
      } else {
        callback();
      }
    });
    _notify();
  }
}
