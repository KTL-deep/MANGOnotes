import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'release_update_checker.dart';

enum AutomaticUpdateKind { windowsSetup, windowsPortable, androidArm64 }

enum AutomaticUpdatePhase { idle, downloading, verifying, ready, failed }

enum AutomaticInstallResult {
  launched,
  permissionRequired,
  unavailable,
  rejected,
}

/// The verified downloader AND native installation/staging bridge must agree
/// on capability. A successful prepare means verified bytes and, for Windows,
/// a native staged update safe for normal exit. Unknown setups fail closed.
abstract interface class AutomaticUpdateBackend {
  Future<AutomaticUpdateKind?> detectCapability();
  Future<bool> prepare(
    OfficialRelease release, {
    required bool Function() cancelled,
    required void Function(int received, int total) onProgress,
    required VoidCallback onVerifying,
  });
  Future<void> cancelPrepared();
  Future<AutomaticInstallResult> requestAndroidInstall();
  Future<bool> openAndroidInstallSettings();
}

/// Device-local opt-in, independent from the existing default-on release checker.
/// No automatic install request is made here; the Android handoff is an explicit
/// user action, Windows normal-exit staging is owned by the native backend.
class AutomaticUpdateController extends ChangeNotifier {
  AutomaticUpdateController({
    required this.backend,
    required this.readSetting,
    required this.writeSetting,
    this.manualOnly = false,
  });

  static const enabledKey = 'automaticUpdateEnabled';
  static const manualConsentKey = 'manualUpdateConsentV1';
  final bool manualOnly;
  String? _manualGrant;
  String? get manualConsentNonce => _manualGrant?.split('|').last;
  Future<bool> hasManualConsent() async {
    final grant = _manualGrant;
    if (!manualOnly ||
        grant == null ||
        !enabled ||
        (release ?? _candidate) == null ||
        !grant.startsWith('${(release ?? _candidate)!.version}|'))
      return false;
    try {
      return await readSetting(manualConsentKey) == grant &&
          _manualGrant == grant &&
          enabled;
    } catch (_) {
      return false;
    }
  }

  static const attemptedVersionKey = 'automaticUpdateAttemptedVersion';
  final AutomaticUpdateBackend backend;
  final Future<String?> Function(String) readSetting;
  final Future<void> Function(String, String) writeSetting;

  bool _disposed = false, _started = false, _cancelled = false;
  bool _preparing = false, _cancelling = false;
  Future<bool>? _cancelOperation;
  bool revocationUncertain = false;
  String? preferenceError;
  bool initialized = false, enabled = false, savingPreference = false;
  bool requestingInstall = false;
  AutomaticUpdateKind? kind;
  bool get supported => kind != null;
  AutomaticUpdatePhase phase = AutomaticUpdatePhase.idle;
  AutomaticInstallResult? installResult;
  double? progress;
  OfficialRelease? release;
  OfficialRelease? _candidate;
  String? _attempted;
  int _revision = 0;
  final _deferredVersions = <String>{};
  Completer<void>? _prepareSettled;
  bool _deferring = false;
  bool get busy =>
      phase == AutomaticUpdatePhase.downloading ||
      phase == AutomaticUpdatePhase.verifying;
  bool get androidReady =>
      enabled &&
      kind == AutomaticUpdateKind.androidArm64 &&
      phase == AutomaticUpdatePhase.ready &&
      !requestingInstall &&
      !savingPreference &&
      !revocationUncertain &&
      !_cancelled;
  bool get canRetry =>
      enabled &&
      supported &&
      !busy &&
      !_preparing &&
      !_deferring &&
      !_cancelling &&
      !requestingInstall &&
      !savingPreference &&
      !revocationUncertain &&
      _candidate != null &&
      phase != AutomaticUpdatePhase.ready;

  /// Positive primary-window acknowledgement for the native exit gate. Missing
  /// or false is a deny, independently of native durable opt-in and generation.
  bool get allowAutomaticInstallOnExit =>
      initialized &&
      enabled &&
      (!manualOnly || _manualGrant != null) &&
      (kind == AutomaticUpdateKind.windowsSetup ||
          kind == AutomaticUpdateKind.windowsPortable) &&
      phase == AutomaticUpdatePhase.ready &&
      !savingPreference &&
      !revocationUncertain &&
      !_cancelled &&
      !_cancelling &&
      !busy;

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  Future<void> start() async {
    if (_disposed || _started) return;
    _started = true;
    try {
      if (manualOnly) {
        // A fresh UI session cannot inherit authority from a previous process.
        // Native root leases prevent startup during an active installer.
        await writeSetting(manualConsentKey, '');
        await backend.cancelPrepared();
        if (_disposed) return;
        kind = await backend.detectCapability();
        enabled = false;
      } else {
        final detected = await backend.detectCapability();
        final preference = await readSetting(enabledKey);
        final attempted = await readSetting(attemptedVersionKey);
        if (_disposed) return;
        kind = detected;
        enabled = kind != null && preference == 'true';
        _attempted = attempted;
      }
    } catch (_) {
      if (_disposed) return;
      kind = null;
      enabled = false;
    }
    initialized = true;
    _changed();
    _maybePrepare();
  }

  /// Exact-version, nonce-bound authorization; called only by a user tap.
  Future<bool> authorizeManual(OfficialRelease candidate) async {
    if (!manualOnly ||
        _disposed ||
        !initialized ||
        !supported ||
        savingPreference ||
        revocationUncertain ||
        busy ||
        _preparing ||
        _cancelling ||
        _deferring ||
        requestingInstall ||
        enabled)
      return false;
    final random = Random.secure();
    final nonce = List.generate(
      32,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final grant = '${candidate.version}|$nonce';
    savingPreference = true;
    final revision = ++_revision;
    _changed();
    try {
      await writeSetting(manualConsentKey, grant);
      if (_disposed || revision != _revision) {
        await writeSetting(manualConsentKey, '');
        return false;
      }
      _manualGrant = grant;
      enabled = true;
      _candidate = candidate;
      _attempted = null;
      _deferredVersions.remove(candidate.version.toString());
    } catch (_) {
      try {
        await writeSetting(manualConsentKey, '');
      } catch (_) {
        revocationUncertain = true;
      }
      preferenceError = 'enableNotSaved';
      phase = AutomaticUpdatePhase.failed;
      return false;
    } finally {
      savingPreference = false;
      _changed();
    }
    await _prepare(candidate);
    if (phase == AutomaticUpdatePhase.failed &&
        _manualGrant == grant &&
        !_disposed) {
      // A failed prepare cannot keep durable authority while the error is shown.
      await _revokeManual();
      if (!_disposed) {
        phase = AutomaticUpdatePhase.failed;
        _changed();
      }
    }
    return phase == AutomaticUpdatePhase.ready;
  }

  Future<void> _revokeManual() async {
    if (_disposed || requestingInstall || _deferring) return;
    _deferring = true;
    final pending = _prepareSettled?.future;
    _manualGrant = null;
    enabled = false;
    _invalidate();
    _changed();
    var persisted = false;
    try {
      // Both independent gates deny before any installer launch. Clear
      // durable authority even if native cancellation cannot acknowledge.
      final cancellation = _cancelNative();
      try {
        await writeSetting(manualConsentKey, '');
        persisted = true;
      } catch (_) {}
      final cancelled = await cancellation;
      await pending;
      if (!persisted || !cancelled || revocationUncertain) {
        revocationUncertain = true;
        preferenceError = 'cancelNotConfirmed';
        phase = AutomaticUpdatePhase.failed;
      }
    } finally {
      _deferring = false;
      if (!_disposed) _changed();
    }
  }

  Future<void> setEnabled(bool value) async {
    if (manualOnly ||
        _disposed ||
        !initialized ||
        savingPreference ||
        (value && (!supported || revocationUncertain)) ||
        (value == enabled && !(revocationUncertain && !value)))
      return;
    if (!value) {
      await _disable();
      return;
    }
    savingPreference = true;
    preferenceError = null;
    _changed();
    try {
      await writeSetting(enabledKey, 'true');
      if (!_disposed) enabled = true;
    } catch (_) {
      if (!_disposed) {
        enabled = false;
        preferenceError = 'enableNotSaved';
        phase = AutomaticUpdatePhase.failed;
      }
    } finally {
      savingPreference = false;
      _changed();
    }
    if (enabled) {
      if (_candidate != null)
        _deferredVersions.remove(_candidate!.version.toString());
      _maybePrepare();
    }
  }

  /// Revoke the current in-memory generation before the first await. Both the
  /// durable preference and native stage invalidation must acknowledge; a
  /// failure is visible, blocks any new preparation and denies normal-exit install.
  Future<void> _disable() async {
    savingPreference = true;
    revocationUncertain = true;
    preferenceError = null;
    _invalidate();
    _changed();
    // Start the stage invalidation immediately, and serialize it with any
    // previous cancellation. Persist the deny concurrently; await both before
    // exposing an enabled/disabled result.
    final cancelled = _cancelNative();
    var persisted = false;
    try {
      await writeSetting(enabledKey, 'false');
      persisted = true;
    } catch (_) {}
    final nativeDenied = await cancelled;
    if (_disposed) return;
    // Do not represent an unpersisted opt-out as durable. If it was already
    // disabled, a failed retry does not turn it back on.
    if (persisted) enabled = false;
    revocationUncertain = !persisted || !nativeDenied;
    preferenceError = !persisted && !nativeDenied
        ? 'disableNotConfirmed'
        : !persisted
        ? 'disableNotSaved'
        : !nativeDenied
        ? 'cancelNotConfirmed'
        : null;
    phase = revocationUncertain
        ? AutomaticUpdatePhase.failed
        : AutomaticUpdatePhase.idle;
    savingPreference = false;
    _changed();
  }

  Future<void> retryDisable() async {
    if (revocationUncertain) await setEnabled(false);
  }

  void _invalidate() {
    _cancelled = true;
    ++_revision;
    phase = AutomaticUpdatePhase.idle;
    progress = null;
    installResult = null;
    requestingInstall = false;
    release = null;
  }

  Future<bool> _cancelNative() {
    final pending = _cancelOperation;
    if (pending != null) return pending;
    _cancelling = true;
    final result = () async {
      try {
        await backend.cancelPrepared();
        return true;
      } catch (_) {
        return false;
      }
    }();
    _cancelOperation = result;
    unawaited(
      result.then((_) {
        if (identical(_cancelOperation, result)) {
          _cancelOperation = null;
          _cancelling = false;
        }
      }),
    );
    return result;
  }

  /// Called from checker notifications. Null/dismissal does not cause a retry
  /// or discard a verified update. Keep only the newest candidate seen.
  void observeRelease(OfficialRelease? candidate, {bool explicit = false}) {
    if (manualOnly || _disposed || candidate == null) return;
    if (explicit) _deferredVersions.remove(candidate.version.toString());
    if (_candidate == null ||
        candidate.version.compareTo(_candidate!.version) > 0) {
      _candidate = candidate;
      _changed();
    }
    _maybePrepare();
  }

  void _maybePrepare() {
    final candidate = _candidate;
    if (_disposed ||
        !initialized ||
        !enabled ||
        !supported ||
        savingPreference ||
        revocationUncertain ||
        busy ||
        _preparing ||
        _cancelling ||
        requestingInstall ||
        phase == AutomaticUpdatePhase.ready ||
        candidate == null ||
        _deferring ||
        _deferredVersions.contains(candidate.version.toString()) ||
        _attempted == candidate.version.toString())
      return;
    unawaited(_prepare(candidate));
  }

  Future<void> retry() async {
    if (!canRetry || _disposed || savingPreference) return;
    _deferredVersions.remove(_candidate!.version.toString());
    await _prepare(_candidate!);
  }

  Future<void> _prepare(OfficialRelease candidate) async {
    if (_disposed ||
        !enabled ||
        !supported ||
        savingPreference ||
        revocationUncertain ||
        busy ||
        _preparing ||
        _deferring ||
        _cancelling ||
        requestingInstall)
      return;
    _preparing = true;
    final settled = _prepareSettled = Completer<void>();
    final revision = ++_revision;
    _cancelled = false;
    release = candidate;
    _attempted = candidate.version.toString();
    phase = AutomaticUpdatePhase.downloading;
    progress = null;
    installResult = null;
    _changed();
    bool cancelled() =>
        _disposed ||
        _cancelled ||
        revision != _revision ||
        !enabled ||
        revocationUncertain;
    try {
      // Persist before the request. A failed transfer will not retry every
      // startup, network update or notification rebuild for this version.
      if (!manualOnly) await writeSetting(attemptedVersionKey, _attempted!);
      if (cancelled()) return;
      final prepared = await backend.prepare(
        candidate,
        cancelled: cancelled,
        onProgress: (received, total) {
          if (cancelled()) return;
          phase = AutomaticUpdatePhase.downloading;
          progress = total > 0
              ? (received / total).clamp(0, 1).toDouble()
              : null;
          _changed();
        },
        onVerifying: () {
          if (cancelled()) return;
          phase = AutomaticUpdatePhase.verifying;
          progress = null;
          _changed();
        },
      );
      if (cancelled()) {
        // A late backend result must not remain staged after opt-out/cancel.
        if (!await _cancelNative() && !_disposed) {
          revocationUncertain = true;
          preferenceError ??= 'cancelNotConfirmed';
          phase = AutomaticUpdatePhase.failed;
        }
        return;
      }
      if (!prepared) throw StateError('Preparation not verified');
      phase = AutomaticUpdatePhase.ready;
      progress = 1;
    } catch (_) {
      if (cancelled()) return;
      phase = AutomaticUpdatePhase.failed;
      progress = null;
      if (!await _cancelNative() && !_disposed) {
        revocationUncertain = true;
        preferenceError ??= 'cancelNotConfirmed';
      }
    } finally {
      _preparing = false;
      if (identical(_prepareSettled, settled)) _prepareSettled = null;
      settled.complete();
      if (!_disposed) {
        _changed();
        _maybePrepare();
      }
    }
  }

  /// Later is a session-only defer: deny any new prepare/exit install before
  /// awaiting native invalidation, then permit this release on a future launch.
  Future<void> deferSession(OfficialRelease candidate) async {
    if (_disposed || requestingInstall) return;
    if (manualOnly) {
      if (_manualGrant?.startsWith('${candidate.version}|') == true ||
          savingPreference)
        await _revokeManual();
      return;
    }
    final version = candidate.version.toString();
    _deferredVersions.add(version);
    if (release?.version.toString() != version) return;
    final pending = _prepareSettled?.future;
    _deferring = true;
    _invalidate();
    _changed();
    try {
      final cancelled = await _cancelNative();
      await pending;
      if (_disposed) return;
      if (!cancelled || revocationUncertain) {
        revocationUncertain = true;
        preferenceError = 'cancelNotConfirmed';
        phase = AutomaticUpdatePhase.failed;
        return;
      }
      if (_attempted == version) {
        // The original prepare's preference write has settled before clearing.
        await writeSetting(attemptedVersionKey, '');
        _attempted = null;
      }
    } catch (_) {
      if (!_disposed) {
        revocationUncertain = true;
        preferenceError = 'cancelNotConfirmed';
        phase = AutomaticUpdatePhase.failed;
      }
    } finally {
      _deferring = false;
      if (!_disposed) {
        _changed();
        _maybePrepare();
      }
    }
  }

  Future<void> cancel() async {
    if (manualOnly) {
      await _revokeManual();
      return;
    }
    if (_disposed || savingPreference || _cancelling) return;
    _invalidate();
    _changed();
    final nativeDenied = await _cancelNative();
    if (_disposed) return;
    if (!nativeDenied) {
      revocationUncertain = true;
      preferenceError = 'cancelNotConfirmed';
      phase = AutomaticUpdatePhase.failed;
    }
    _changed();
    _maybePrepare();
  }

  Future<void> requestAndroidInstall() async {
    if (_disposed || !androidReady) return;
    final revision = _revision;
    requestingInstall = true;
    installResult = null;
    _changed();
    try {
      final result = await backend.requestAndroidInstall();
      if (!_disposed && revision == _revision) installResult = result;
    } catch (_) {
      if (!_disposed && revision == _revision)
        installResult = AutomaticInstallResult.rejected;
    } finally {
      if (!_disposed && revision == _revision) {
        requestingInstall = false;
        _changed();
      }
    }
  }

  Future<void> openAndroidInstallSettings() async {
    if (_disposed ||
        !androidReady ||
        installResult != AutomaticInstallResult.permissionRequired)
      return;
    // Opening system settings is not permission approval and must never
    // launch the installation on resume. The next Install tap will reverify.
    try {
      await backend.openAndroidInstallSettings();
    } catch (_) {}
  }

  @override
  void dispose() {
    final wasBusy = busy;
    if (manualOnly && !allowAutomaticInstallOnExit && !requestingInstall) {
      _manualGrant = null;
      unawaited(writeSetting(manualConsentKey, '').catchError((_) {}));
    }
    _disposed = true;
    _cancelled = true;
    ++_revision;
    // A verified, opted-in Windows stage must remain available for the native
    // normal-exit path. Only an in-flight preparation is cancelled here.
    if (wasBusy) unawaited(_cancelNative());
    super.dispose();
  }
}
