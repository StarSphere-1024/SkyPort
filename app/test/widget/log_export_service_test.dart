import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skyport/l10n/app_localizations.dart';
import 'package:skyport/services/log_export_service.dart';

Future<AppLocalizations> exportLog(
  WidgetTester tester,
  TargetPlatform platform,
  Future<void> Function(String) export,
) async {
  Future<void>? operation;
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(platform: platform),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () {
              operation = LogExportService.exportLogs(
                context: context,
                defaultPath: '',
                portName: 'USB/ESP32',
                export: export,
              );
            },
            child: const Text('Export'),
          ),
        ),
      ),
    ),
  );
  final button = find.text('Export');
  await tester.runAsync(() async {
    await tester.tap(button);
    await operation;
  });
  await tester.pumpAndSettle();
  return AppLocalizations.of(tester.element(button));
}

void main() {
  const channel = MethodChannel('skyport/android');

  for (final outcome in ['saved', 'cancelled', 'failed']) {
    testWidgets('Android log export $outcome cleans its temporary copy', (
      tester,
    ) async {
      String? temporaryPath;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'exportFile');
        final arguments = Map<String, Object?>.from(call.arguments as Map);
        final path = arguments['path']! as String;
        expect(await File(path).readAsBytes(), [0, 13, 10, 255]);
        if (outcome == 'failed') {
          throw PlatformException(code: 'export_failed', message: 'Disk full');
        }
        return outcome == 'saved' ? 'content://documents/log.txt' : null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final l10n = await exportLog(tester, TargetPlatform.android, (
        path,
      ) async {
        temporaryPath = path;
        await File(path).writeAsBytes([0, 13, 10, 255]);
      });
      expect(temporaryPath, isNotNull);
      expect(File(temporaryPath!).parent.existsSync(), isFalse);
      expect(find.text(l10n.copyPath), findsNothing);
      if (outcome == 'saved') {
        expect(
          find.text('${l10n.logsExportedTo}content://documents/log.txt'),
          findsOneWidget,
        );
      } else if (outcome == 'cancelled') {
        expect(find.byType(SnackBar), findsNothing);
      } else {
        expect(
          find.text(l10n.exportFailed(l10n.errorPlatform)),
          findsOneWidget,
        );
      }
    });
  }

  for (final (platform, outcome) in [
    (TargetPlatform.windows, 'copied'),
    (TargetPlatform.linux, 'copied'),
    (TargetPlatform.linux, 'expired'),
    (TargetPlatform.linux, 'cancelled'),
    (TargetPlatform.linux, 'failed'),
  ]) {
    testWidgets('${platform.name} log export $outcome', (tester) async {
      final destination = platform == TargetPlatform.windows
          ? r'C:\Log captures\串口.txt'
          : '/tmp/Log captures/串口.txt';
      const picker = MethodChannel('plugins.flutter.io/file_selector');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        picker,
        (call) async => outcome == 'cancelled' ? null : destination,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(picker, null));

      String? copied;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );

      final l10n = await exportLog(tester, platform, (path) async {
        if (outcome == 'cancelled') fail('Export ran after cancelling');
        if (outcome == 'failed') throw PlatformException(code: 'disk_full');
      });
      final copyPath = find.text(l10n.copyPath);
      final success = find.text('${l10n.logsExportedTo}$destination');
      expect(copied, isNull);
      if (outcome == 'cancelled') {
        expect(find.byType(SnackBar), findsNothing);
      } else if (outcome == 'failed') {
        expect(
          find.text(l10n.exportFailed(l10n.errorPlatform)),
          findsOneWidget,
        );
        expect(success, findsNothing);
        expect(copyPath, findsNothing);
      } else {
        expect(success, findsOneWidget);
        expect(copyPath, findsOneWidget);
        expect(find.byType(IconButton), findsNothing);
        if (outcome == 'copied') {
          await tester.tap(copyPath);
          expect(copied, destination);
        } else {
          await tester.pump(const Duration(seconds: 5));
          await tester.pumpAndSettle();
          expect(success, findsNothing);
          expect(copied, isNull);
        }
      }
    });
  }
}
