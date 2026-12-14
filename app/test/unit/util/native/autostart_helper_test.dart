import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/util/native/autostart_helper.dart';
import 'package:package_info_plus/package_info_plus.dart';

const _platformChannel = MethodChannel('org.localsend.localsend_app/platform');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late List<MethodCall> portalCalls;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('localsend_autostart_test_');
    portalCalls = [];
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    debugLinuxEnvironmentOverride = {
      'HOME': tempDir.path,
      'XDG_CONFIG_HOME': '${tempDir.path}/xdg-config',
    };
    debugResolvedExecutableOverride = () => '/app/localsend_app';
    PackageInfo.setMockInitialValues(
      appName: 'LocalSend',
      packageName: 'localsend_app',
      version: '1.19.2',
      buildNumber: '67',
      buildSignature: '',
    );
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    debugIsFlatpakOverride = null;
    debugLinuxEnvironmentOverride = null;
    debugResolvedExecutableOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_platformChannel, null);
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('Flatpak autostart via XDG Background portal', () {
    setUp(() {
      debugIsFlatpakOverride = () => true;
    });

    test('enables autostart without --hidden and omits commandline', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_platformChannel, (call) async {
        portalCalls.add(call);
        return {'response': 0, 'autostart': true, 'background': true};
      });

      final legacyDesktopFile = File('${tempDir.path}/xdg-config/autostart/localsend_app.desktop')..createSync(recursive: true);
      expect(await isAutoStartEnabled(), isFalse);

      final success = await enableAutoStart(startHidden: false);
      expect(success, isTrue);
      expect(portalCalls, hasLength(1));
      expect(portalCalls.single.method, 'requestBackgroundAutostart');
      expect(portalCalls.single.arguments, {'autostart': true});
      expect(await isAutoStartEnabled(), isTrue);
      expect(await isAutoStartHidden(), isFalse);
      expect(legacyDesktopFile.existsSync(), isFalse);
    });

    test('enables autostart with --hidden using resolved executable commandline', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_platformChannel, (call) async {
        portalCalls.add(call);
        return {'response': 0, 'autostart': true, 'background': true};
      });

      final success = await enableAutoStart(startHidden: true);
      expect(success, isTrue);
      expect(portalCalls, hasLength(1));
      expect(portalCalls.single.arguments, {
        'autostart': true,
        'commandline': ['/app/localsend_app', startHiddenFlag],
      });
      expect(await isAutoStartEnabled(), isTrue);
      expect(await isAutoStartHidden(), isTrue);
    });

    test('toggling startHidden off updates portal and persisted state', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_platformChannel, (call) async {
        portalCalls.add(call);
        return {'response': 0, 'autostart': true, 'background': true};
      });

      expect(await enableAutoStart(startHidden: true), isTrue);
      expect(await isAutoStartHidden(), isTrue);

      expect(await enableAutoStart(startHidden: false), isTrue);
      expect(portalCalls.last.arguments, {'autostart': true});
      expect(await isAutoStartEnabled(), isTrue);
      expect(await isAutoStartHidden(), isFalse);
    });

    test('returns false and keeps state disabled when portal denies permission', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_platformChannel, (call) async {
        portalCalls.add(call);
        return {'response': 1, 'autostart': false, 'background': false};
      });

      final success = await enableAutoStart(startHidden: true);
      expect(success, isFalse);
      expect(await isAutoStartEnabled(), isFalse);
      expect(await isAutoStartHidden(), isFalse);
    });

    test('returns false when portal call throws PlatformException', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_platformChannel, (call) async {
        throw PlatformException(code: 'PORTAL_ERROR', message: 'Service unknown');
      });

      expect(await enableAutoStart(startHidden: false), isFalse);
      expect(await isAutoStartEnabled(), isFalse);
    });

    test('disables autostart via portal and removes persisted state', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_platformChannel, (call) async {
        portalCalls.add(call);
        final args = call.arguments as Map;
        final autostart = args['autostart'] as bool;
        return {'response': 0, 'autostart': autostart, 'background': true};
      });

      expect(await enableAutoStart(startHidden: true), isTrue);
      expect(await isAutoStartEnabled(), isTrue);

      expect(await disableAutoStart(), isTrue);
      expect(portalCalls.last.arguments, {'autostart': false});
      expect(await isAutoStartEnabled(), isFalse);
      expect(await isAutoStartHidden(), isFalse);
    });

    test('disabling autostart succeeds even if background permission was revoked externally', () async {
      var allowBackground = true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_platformChannel, (call) async {
        portalCalls.add(call);
        if (!allowBackground) {
          return {'response': 1, 'autostart': false, 'background': false};
        }
        return {'response': 0, 'autostart': true, 'background': true};
      });

      expect(await enableAutoStart(startHidden: false), isTrue);
      allowBackground = false;

      expect(await disableAutoStart(), isTrue);
      expect(await isAutoStartEnabled(), isFalse);
    });

    test('handles corrupted portal state file safely', () async {
      final stateFile = File('${tempDir.path}/xdg-config/autostart_portal.json')..createSync(recursive: true);
      stateFile.writeAsStringSync('{not valid json');

      expect(await isAutoStartEnabled(), isFalse);
      expect(await isAutoStartHidden(), isFalse);
    });
  });

  group('Non-Flatpak Linux autostart via desktop file', () {
    setUp(() {
      debugIsFlatpakOverride = () => false;
      debugResolvedExecutableOverride = () => '/usr/bin/localsend_app';
    });

    test('writes, reads, and deletes desktop entry in XDG_CONFIG_HOME', () async {
      expect(await isAutoStartEnabled(), isFalse);
      expect(await isAutoStartHidden(), isFalse);

      expect(await enableAutoStart(startHidden: true), isTrue);
      expect(portalCalls, isEmpty);

      final desktopFile = File('${tempDir.path}/xdg-config/autostart/localsend_app.desktop');
      expect(desktopFile.existsSync(), isTrue);
      expect(desktopFile.readAsStringSync(), contains('Exec=/usr/bin/localsend_app --hidden'));
      expect(await isAutoStartEnabled(), isTrue);
      expect(await isAutoStartHidden(), isTrue);

      expect(await disableAutoStart(), isTrue);
      expect(desktopFile.existsSync(), isFalse);
      expect(await isAutoStartEnabled(), isFalse);
      expect(await disableAutoStart(), isTrue);
    });
  });
}
