import 'dart:io';

import 'package:flutter/foundation.dart';

import '../platform.dart';
import 'automatic_update_controller.dart';
import 'release_update_checker.dart';
import 'update_download.dart';

typedef UpdateNativeCall =
    Future<dynamic> Function(String method, Map<String, dynamic> args);

/// The UI's opt-in never authorizes an installation by itself. Each handoff
/// goes through the platform's independent signature/path/identity validation.
/// Windows owns normal-exit staging and rechecks durable consent; Android
/// explicitly hands off to the OS package installer only on a user tap.
class NativeAutomaticUpdateBackend implements AutomaticUpdateBackend {
  NativeAutomaticUpdateBackend({
    required this.currentVersion,
    required this.databaseSchema,
    required this.readOptIn,
    this.manualConsentNonce,
    required this.isForeground,
    required this.beginAndroidHandoff,
    required this.endAndroidHandoff,
    UpdateNativeCall? nativeCall,
    UpdateDownloadService? service,
    bool? windows,
    bool? android,
  }) : _call = nativeCall ?? ((method, args) => Native.call(method, args)),
       _windows = windows ?? Platform.isWindows,
       _android = android ?? Platform.isAndroid {
    _service =
        service ??
        UpdateDownloadService(
          verifyManifest: (manifest, signature, keyId) async =>
              await _call('verifyUpdateManifest', {
                'manifestBase64': manifest,
                'signatureBase64': signature,
                'keyId': keyId,
              }) ==
              true,
        );
  }

  final String currentVersion;
  final int Function() databaseSchema;
  final Future<bool> Function() readOptIn;
  final String? Function()? manualConsentNonce;
  final bool Function() isForeground;
  final Future<bool> Function() beginAndroidHandoff;
  final Future<void> Function(bool launched) endAndroidHandoff;
  final UpdateNativeCall _call;
  final bool _windows, _android;
  late final UpdateDownloadService _service;
  AutomaticUpdateKind? _kind;
  Directory? _cache;
  VerifiedUpdate? _prepared, _setupRecovery;
  int _revision = 0;
  bool _preparing = false, _installing = false;

  StableReleaseVersion? get _installed =>
      StableReleaseVersion.parse(currentVersion);

  @override
  Future<AutomaticUpdateKind?> detectCapability() async {
    _kind = null;
    _cache = null;
    try {
      if (_installed == null || databaseSchema() <= 0 || _windows == _android)
        return null;
      if (_windows) {
        final capability = await _call('windowsUpdateCapability', {});
        if (capability is! Map || capability['supported'] != true) return null;
        _kind = switch (capability['platform']) {
          'windows-portable' => AutomaticUpdateKind.windowsPortable,
          'windows-setup' => AutomaticUpdateKind.windowsSetup,
          _ => null,
        };
        if (_kind == null) return null;
      } else {
        if (await _call('androidUpdateCapability', {}) != true) return null;
        _kind = AutomaticUpdateKind.androidArm64;
      }
      final path = await _call('updateCacheDirectory', {});
      if (path is! String || path.isEmpty) {
        _kind = null;
        return null;
      }
      _cache = Directory(path);
      if (!await _cache!.exists()) {
        _kind = null;
        _cache = null;
      }
    } catch (_) {
      _kind = null;
      _cache = null;
    }
    return _kind;
  }

  Future<bool> _consented() async {
    try {
      return await readOptIn();
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> prepare(
    OfficialRelease release, {
    required bool Function() cancelled,
    required void Function(int, int) onProgress,
    required VoidCallback onVerifying,
  }) async {
    if (_preparing ||
        _installing ||
        _prepared != null ||
        _kind == null ||
        _cache == null ||
        _installed == null ||
        cancelled())
      return false;
    final revision = ++_revision;
    bool stopped() => revision != _revision || cancelled();
    final target = switch (_kind!) {
      AutomaticUpdateKind.windowsPortable =>
        UpdateDownloadTarget.windowsPortable,
      AutomaticUpdateKind.androidArm64 => UpdateDownloadTarget.androidArm64,
      AutomaticUpdateKind.windowsSetup => UpdateDownloadTarget.windowsSetup,
    };
    _preparing = true;
    VerifiedUpdate? verified, recovery;
    var windowsStaged = false;
    var successful = false;
    try {
      if (stopped() || !await _consented() || stopped()) return false;
      if (target == UpdateDownloadTarget.windowsSetup) {
        // A Setup update always has a separately authenticated exact current
        // installer available for repair; never stage an irrecoverable pair.
        recovery = await _service.prepareSetupRecovery(
          _installed!,
          cacheDirectory: _cache!,
          cancelled: stopped,
          onProgress: onProgress,
        );
        if (stopped() ||
            !await _consented() ||
            !recovery.isSetupRecovery ||
            recovery.version.compareTo(_installed!) != 0 ||
            recovery.databaseSchema != databaseSchema())
          return false;
      }
      verified = await _service.prepare(
        _installed!,
        target: target,
        cacheDirectory: _cache!,
        expectedVersion: release.version,
        cancelled: stopped,
        onProgress: onProgress,
      );
      if (stopped() ||
          !await _consented() ||
          verified.databaseSchema != databaseSchema())
        return false;
      onVerifying();
      // Revalidate the exact release and bytes immediately before native staging.
      await _service.revalidate(
        verified,
        installed: _installed!,
        cancelled: stopped,
      );
      if (recovery != null) {
        await _service.revalidate(
          recovery,
          installed: _installed!,
          cancelled: stopped,
        );
      }
      if (stopped() || !await _consented()) return false;
      if (_windows) {
        final nonce = manualConsentNonce?.call();
        if (manualConsentNonce != null &&
            (nonce == null || !RegExp(r'^[a-f0-9]{64}$').hasMatch(nonce)))
          return false;
        final result = await _call('stageWindowsUpdate', {
          if (nonce != null) 'manualConsentNonce': nonce,
          ...verified.nativeArguments,
          if (recovery != null) 'recovery': recovery.nativeArguments,
        });
        windowsStaged = result is Map && result['ready'] == true;
        if (!windowsStaged) return false;
      }
      if (stopped() || !await _consented()) return false;
      _prepared = verified;
      _setupRecovery = recovery;
      successful = true;
      return true;
    } catch (_) {
      return false;
    } finally {
      if (!successful && (verified != null || recovery != null)) {
        var safeToDiscard = !windowsStaged;
        if (windowsStaged) {
          try {
            safeToDiscard = await _call('cancelWindowsUpdate', {}) == true;
          } catch (_) {}
        }
        if (safeToDiscard) {
          if (verified != null) await _service.discard(verified);
          if (recovery != null) await _service.discard(recovery);
        }
      }
      _preparing = false;
    }
  }

  @override
  Future<void> cancelPrepared() async {
    ++_revision;
    final prepared = _prepared, recovery = _setupRecovery;
    // Native cancellation is authoritative for a Windows staged helper. If it
    // cannot be confirmed, retain verified bytes and fail rather than deleting
    // the helper's input; native normal-exit additionally requires durable opt-in.
    if (_windows && (prepared != null || _preparing)) {
      if (await _call('cancelWindowsUpdate', {}) != true) {
        throw StateError('Unable to cancel native pending update');
      }
    }
    _prepared = null;
    _setupRecovery = null;
    if (prepared != null) await _service.discard(prepared);
    if (recovery != null) await _service.discard(recovery);
  }

  @override
  Future<AutomaticInstallResult> requestAndroidInstall() async {
    final prepared = _prepared;
    if (!_android ||
        _kind != AutomaticUpdateKind.androidArm64 ||
        prepared == null ||
        _installing ||
        !isForeground() ||
        _installed == null)
      return AutomaticInstallResult.unavailable;
    final revision = _revision;
    _installing = true;
    var handoff = false, launched = false;
    bool stopped() => revision != _revision || !isForeground();
    try {
      if (!await _consented() || stopped())
        return AutomaticInstallResult.unavailable;
      if (await _call('canInstallAndroidUpdate', {}) != true)
        return AutomaticInstallResult.permissionRequired;
      await _service.revalidate(
        prepared,
        installed: _installed!,
        cancelled: stopped,
      );
      if (stopped() ||
          !await _consented() ||
          prepared.databaseSchema != databaseSchema())
        return AutomaticInstallResult.rejected;
      final payloadGeneration = await _call(
        'androidUpdatePayloadGeneration',
        {},
      );
      if (payloadGeneration is! int || payloadGeneration < 0 || stopped())
        return AutomaticInstallResult.rejected;
      handoff = await beginAndroidHandoff();
      if (!handoff || stopped() || !await _consented() || stopped()) {
        return AutomaticInstallResult.rejected;
      }
      // Native copies to its own private FileProvider-only path, independently
      // revalidates the manifest/hash/APK certificate/package/version/ABI, and
      // invokes only the system confirmation UI.
      final result = switch (await _call('installAndroidUpdate', {
        ...prepared.nativeArguments,
        'payloadGeneration': payloadGeneration,
      })) {
        'launched' => AutomaticInstallResult.launched,
        'permissionRequired' => AutomaticInstallResult.permissionRequired,
        'unavailable' => AutomaticInstallResult.unavailable,
        _ => AutomaticInstallResult.rejected,
      };
      launched = result == AutomaticInstallResult.launched;
      return result;
    } catch (_) {
      return AutomaticInstallResult.rejected;
    } finally {
      if (handoff) await endAndroidHandoff(launched);
      _installing = false;
    }
  }

  @override
  Future<bool> openAndroidInstallSettings() async {
    if (!_android ||
        _kind != AutomaticUpdateKind.androidArm64 ||
        _prepared == null ||
        !isForeground() ||
        !await _consented())
      return false;
    try {
      return await _call('openAndroidInstallSettings', {}) == true;
    } catch (_) {
      return false;
    }
  }
}
