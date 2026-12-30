import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/ui/compact_settings_switch.dart';
import 'package:folio/data/automatic_update_controller.dart';
import 'package:folio/data/release_update_checker.dart';
import 'package:folio/ui/release_update_widgets.dart';
import 'package:folio/main.dart' as app;
import 'package:folio/library.dart';
import 'package:folio/ui/theme.dart';
import 'release_update_checker_test.dart' show Fixture, release;

class FakeAutomatic implements AutomaticUpdateBackend {
  AutomaticUpdateKind? capability = AutomaticUpdateKind.windowsSetup;
  int prepares = 0, cancels = 0, installs = 0, settings = 0;
  bool reject = false, cancelFails = false;
  Completer<void>? cancelReply;
  Completer<bool>? pending;
  bool Function()? cancellation;
  AutomaticInstallResult installResult = AutomaticInstallResult.launched;
  @override Future<AutomaticUpdateKind?> detectCapability() async => capability;
  @override Future<bool> prepare(OfficialRelease release, {
    required bool Function() cancelled, required void Function(int,int) onProgress,
    required VoidCallback onVerifying,
  }) async {
    prepares++;
    cancellation = cancelled;
    onProgress(25,100);
    if (pending != null) return pending!.future;
    onVerifying();
    return !reject;
  }
  @override Future<void> cancelPrepared() async { cancels++; if (cancelReply != null) await cancelReply!.future; if (cancelFails) throw StateError('cancel failed'); }
  @override Future<AutomaticInstallResult> requestAndroidInstall() async { installs++; return installResult; }
  @override Future<bool> openAndroidInstallSettings() async { settings++; return true; }
}

AutomaticUpdateController controller(FakeAutomatic b, Map<String,String> prefs) => AutomaticUpdateController(
  backend:b, readSetting:(key) async=>prefs[key], writeSetting:(key,value) async { prefs[key]=value; });
OfficialRelease latest() => OfficialRelease.parse(release('v1.13.0'))!;
Future<void> settle() async { for(var i=0;i<8;i++) { await Future<void>.delayed(Duration.zero); } }
Finder key(String name)=>find.byKey(ValueKey(name));

void main() {
  test('default off, opt-in persisted, one attempt, ready never calls install', () async {
    final b=FakeAutomatic(); final prefs=<String,String>{}; final c=controller(b,prefs);
    await c.start(); c.observeRelease(latest()); await settle();
    expect(c.enabled,false); expect(b.prepares,0);
    await c.setEnabled(true); await settle();
    expect(prefs[AutomaticUpdateController.enabledKey],'true');
    expect(prefs[AutomaticUpdateController.attemptedVersionKey],'1.13.0');
    expect(c.phase,AutomaticUpdatePhase.ready); expect(b.prepares,1); expect(b.installs,0);
    c.observeRelease(latest()); await settle(); expect(b.prepares,1);
    await c.requestAndroidInstall(); expect(b.installs,0);
    c.dispose(); expect(b.cancels,0,reason:'prepared Windows update survives normal exit for native host');
  });

  test('unsupported setup and persistence failure fail closed', () async {
    final b=FakeAutomatic()..capability=null;
    final c=controller(b,{AutomaticUpdateController.enabledKey:'true'});
    await c.start(); c.observeRelease(latest()); await c.setEnabled(true); await settle();
    expect(c.supported,false);expect(c.enabled,false);expect(b.prepares,0);c.dispose();
    final supported=FakeAutomatic();
    final bad=AutomaticUpdateController(backend:supported, readSetting:(_) async=>null,
      writeSetting:(_,_) async=>throw StateError('unwritable'));
    await bad.start();bad.observeRelease(latest());await bad.setEnabled(true);await settle();
    expect(bad.enabled,false);expect(supported.prepares,0);bad.dispose();
  });

  test('failed attempt remains throttled across restart; explicit retry allowed', () async {
    final prefs={AutomaticUpdateController.enabledKey:'true'};
    final b=FakeAutomatic()..reject=true; final c=controller(b,prefs);
    c.observeRelease(latest()); await c.start(); await settle();
    expect(c.phase,AutomaticUpdatePhase.failed);expect(b.prepares,1);
    c.observeRelease(latest());await settle();expect(b.prepares,1);c.dispose();
    final next=FakeAutomatic();final d=controller(next,prefs);
    await d.start();d.observeRelease(latest());await settle();expect(next.prepares,0);
    expect(d.canRetry,true);await d.retry();expect(next.prepares,1);expect(d.phase,AutomaticUpdatePhase.ready);d.dispose();
  });

  test('opt-out during download discards late verified result', () async {
    final b=FakeAutomatic()..pending=Completer<bool>();
    final prefs={AutomaticUpdateController.enabledKey:'true'};final c=controller(b,prefs);
    await c.start();c.observeRelease(latest());await settle();
    expect(c.phase,AutomaticUpdatePhase.downloading);expect(c.progress,.25);
    await c.setEnabled(false);await settle();expect(b.cancellation!(),true);
    b.pending!.complete(true);await settle();
    expect(c.enabled,false);expect(c.phase,isNot(AutomaticUpdatePhase.ready));expect(b.cancels,greaterThanOrEqualTo(2));
    expect(prefs[AutomaticUpdateController.enabledKey],'false');c.dispose();
  });

  test('disable immediately denies close, awaits cancellation and durable preference', () async {
    final b=FakeAutomatic();final prefs={AutomaticUpdateController.enabledKey:'true'};
    final c=controller(b,prefs);await c.start();c.observeRelease(latest());await settle();
    expect(c.allowAutomaticInstallOnExit,true);
    b.cancelReply=Completer<void>();
    final disabling=c.setEnabled(false);
    // Native can ask for close eligibility before any async cancellation/write returns.
    expect(c.allowAutomaticInstallOnExit,false);expect(c.enabled,true);
    expect(c.savingPreference,true);expect(c.revocationUncertain,true);
    await settle();expect(prefs[AutomaticUpdateController.enabledKey],'false');
    expect(c.savingPreference,true,reason:'must await native cancellation');
    expect(c.enabled,true,reason:'do not claim a completed disable yet');
    b.cancelReply!.complete();await disabling;
    expect(c.enabled,false);expect(c.revocationUncertain,false);
    expect(c.allowAutomaticInstallOnExit,false);c.dispose();
  });

  test('both disable operations fail: keep actual preference, deny exit, retry explicitly', () async {
    final b=FakeAutomatic();final prefs={AutomaticUpdateController.enabledKey:'true'};
    var failWrite=false;
    final c=AutomaticUpdateController(backend:b, readSetting:(key) async=>prefs[key],
      writeSetting:(key,value) async {if(failWrite&&key==AutomaticUpdateController.enabledKey) throw StateError('write failed');prefs[key]=value;});
    await c.start();c.observeRelease(latest());await settle();expect(c.allowAutomaticInstallOnExit,true);
    failWrite=true;b.cancelFails=true;
    final disabling=c.setEnabled(false);expect(c.allowAutomaticInstallOnExit,false);await disabling;
    expect(c.enabled,true);expect(c.preferenceError,'disableNotConfirmed');
    expect(c.revocationUncertain,true);expect(c.allowAutomaticInstallOnExit,false);expect(c.canRetry,false);
    c.observeRelease(OfficialRelease.parse(release('v1.13.1'))!);await settle();expect(b.prepares,1);
    await c.requestAndroidInstall();expect(b.installs,0);
    failWrite=false;b.cancelFails=false;await c.retryDisable();
    expect(c.enabled,false);expect(c.revocationUncertain,false);expect(c.preferenceError,isNull);
    expect(c.allowAutomaticInstallOnExit,false);c.dispose();
  });

  for(final failure in ['persistence','native']) {
    test('partial opt-out failure $failure accurately reports durable preference', () async {
      final b=FakeAutomatic();final prefs={AutomaticUpdateController.enabledKey:'true'};
      var fail=false;
      final c=AutomaticUpdateController(backend:b,readSetting:(key) async=>prefs[key],
        writeSetting:(key,value) async {if(fail&&failure=='persistence'&&key==AutomaticUpdateController.enabledKey)throw StateError('write failed');prefs[key]=value;});
      await c.start();c.observeRelease(latest());await settle();expect(c.allowAutomaticInstallOnExit,true);
      fail=true;b.cancelFails=failure=='native';await c.setEnabled(false);
      expect(c.enabled,failure=='persistence');expect(c.revocationUncertain,true);
      expect(c.preferenceError,failure=='persistence'?'disableNotSaved':'cancelNotConfirmed');
      expect(c.allowAutomaticInstallOnExit,false);
      fail=false;b.cancelFails=false;await c.retryDisable();expect(c.enabled,false);expect(c.revocationUncertain,false);c.dispose();
    });
  }

  testWidgets('failed disabling shows explicit retry and accurate switch', (tester) async {
    final b=FakeAutomatic()..cancelFails=true;
    final prefs={AutomaticUpdateController.enabledKey:'true'};
    final c=AutomaticUpdateController(backend:b,readSetting:(key) async=>prefs[key],
      writeSetting:(key,value) async {if(key==AutomaticUpdateController.enabledKey)throw StateError('write failed');prefs[key]=value;});
    await c.start();c.observeRelease(latest());await tester.pump();
    await tester.pumpWidget(MaterialApp(home:Scaffold(body:AutomaticUpdateSection(controller:c,
      translate:(en,_)=>en,openRelease:(_) async{}))));
    await tester.pumpAndSettle();await tester.tap(key('release-auto-install-toggle'));await tester.pumpAndSettle();
    expect(tester.widget<CompactSettingsSwitch>(key('release-auto-install-toggle')).value,true);
    expect(find.textContaining('Could not save the setting or confirm cancellation'),findsOneWidget);
    expect(key('release-auto-retry-disable'),findsOneWidget);expect(c.allowAutomaticInstallOnExit,false);
    await tester.pumpWidget(const SizedBox.shrink());c.dispose();
  });

  test('Android installer requires explicit tap and settings never launches again', () async {
    final b=FakeAutomatic()..capability=AutomaticUpdateKind.androidArm64
      ..installResult=AutomaticInstallResult.permissionRequired;
    final c=controller(b,{AutomaticUpdateController.enabledKey:'true'});
    await c.start();c.observeRelease(latest());await settle();expect(c.phase,AutomaticUpdatePhase.ready);
    expect(b.installs,0);await c.requestAndroidInstall();expect(b.installs,1);
    expect(c.installResult,AutomaticInstallResult.permissionRequired);
    await c.openAndroidInstallSettings();expect(b.settings,1);expect(b.installs,1);
    b.installResult=AutomaticInstallResult.launched;await c.requestAndroidInstall();
    expect(b.installs,2);expect(c.installResult,AutomaticInstallResult.launched);expect(c.phase,AutomaticUpdatePhase.ready);c.dispose();
  });

  for(final kind in [AutomaticUpdateKind.windowsSetup, AutomaticUpdateKind.androidArm64, null]) {
    testWidgets('Compact settings, manual checker independent, capability=$kind', (tester) async {
      tester.view.physicalSize=const Size(320,800);tester.view.devicePixelRatio=1;
      addTearDown(tester.view.resetPhysicalSize);addTearDown(tester.view.resetDevicePixelRatio);
      final b=FakeAutomatic()..capability=kind;final prefs=<String,String>{};final c=controller(b,prefs);
      final f=Fixture();final checker=f.checker();addTearDown(c.dispose);addTearDown(checker.dispose);
      await c.start();await checker.start();c.observeRelease(checker.notice);
      await tester.pumpWidget(MaterialApp(builder:(context,child)=>MediaQuery(
        data:MediaQuery.of(context).copyWith(textScaler:const TextScaler.linear(2)),child:child!),
        home:Scaffold(body:SingleChildScrollView(child:ReleaseUpdateSettings(checker:checker,
          automatic:c,translate:(en,_)=>en,openRelease:(_) async{})))));
      await tester.pumpAndSettle();
      final toggle=key('release-auto-install-toggle');
      expect(tester.widget<CompactSettingsSwitch>(toggle).value,false);
      expect(tester.widget<CompactSettingsSwitch>(key('release-update-automatic')).value,true);
      expect(tester.widget<CompactSettingsSwitch>(toggle).onChanged==null,kind==null);
      if(kind!=null){
        await tester.ensureVisible(toggle);await tester.tap(toggle);await tester.pumpAndSettle();
        expect(c.phase,AutomaticUpdatePhase.ready);expect(b.installs,0);
        expect(key('release-auto-install'),kind==AutomaticUpdateKind.androidArm64?findsOneWidget:findsNothing);
        if(kind==AutomaticUpdateKind.androidArm64){
          await tester.ensureVisible(key('release-auto-install'));await tester.tap(key('release-auto-install'));await tester.pumpAndSettle();
          expect(b.installs,1);
        }
      } else {
        expect(find.textContaining('unavailable for this setup'),findsOneWidget);
      }
      await tester.ensureVisible(key('release-update-check'));await tester.tap(key('release-update-check'));await tester.pumpAndSettle();
      expect(f.requests,hasLength(2));expect(key('release-update-manual-open'),findsOneWidget);
      expect(tester.takeException(),isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      f.assertClosed();
    });
  }
  testWidgets('Real Home wires optional updater without automatic download before opt-in', (tester) async {
    tester.view.physicalSize=const Size(1280,800);tester.view.devicePixelRatio=1;
    addTearDown(tester.view.resetPhysicalSize);addTearDown(tester.view.resetDevicePixelRatio);
    final lib=Library()..language='en'..autoCorrect=false;
    addTearDown(lib.dispose);
    final b=FakeAutomatic();final prefs=<String,String>{};final auto=controller(b,prefs);
    final f=Fixture();final checker=f.checker();
    await tester.pumpWidget(MaterialApp(theme:FolioTheme.build(dark:false,accentId:lib.accent),
      home:app.Home(lib:lib,updateChecker:checker,automaticUpdateController:auto)));
    await tester.pumpAndSettle();
    expect(auto.initialized,true);expect(auto.enabled,false);expect(b.prepares,0);
    expect(key('release-update-notice'),findsOneWidget);
    await tester.tap(key('workspace-more-menu'));await tester.pumpAndSettle();
    await tester.tap(find.text('Settings').first);await tester.pumpAndSettle();
    final toggle=key('release-auto-install-toggle');await tester.ensureVisible(toggle);await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(b.prepares,1);expect(auto.phase,AutomaticUpdatePhase.ready);expect(b.installs,0);
    expect(tester.widget<CompactSettingsSwitch>(key('release-update-automatic')).value,true);
    expect(find.textContaining('normal safe exit'),findsOneWidget);
    expect(tester.takeException(),isNull);
    Navigator.of(tester.element(key('settings-dialog'))).pop();await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());await tester.pumpAndSettle();
    f.assertClosed();
  });
}