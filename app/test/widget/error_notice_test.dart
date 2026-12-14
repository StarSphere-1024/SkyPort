import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skyport/host_core.dart';
import 'package:skyport/l10n/app_localizations.dart';
import 'package:skyport/main.dart';
import 'package:skyport/src/rust/api.dart' as rust;
import 'package:skyport/utils/error_messages.dart';
import 'package:skyport/widgets/shared/error_notice.dart';

void main() {
  test('oversized search queries have structured bilingual messages', () async {
    const error = rust.CoreError(
      kind: rust.ErrorKind.invalidArgument,
      code: rust.ErrorCode.searchQueryTooLarge,
      message: 'private native query limit diagnostic',
      bytesWritten: 0,
    );
    for (final language in ['en', 'zh']) {
      final l10n = await AppLocalizations.delegate.load(Locale(language));
      final message = localizedError(l10n, error);
      expect(message, l10n.errorSearchQueryTooLarge);
      expect(message, contains('64 KiB'));
      expect(message, isNot(contains(error.message)));
      expect(errorDiagnostics(error), contains('searchQueryTooLarge'));
      if (language == 'zh') {
        expect(message, matches(RegExp(r'[\u4e00-\u9fff]')));
      }
    }
  });

  testWidgets('error notices expire and can be closed manually', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showErrorNotice(context, StateError('failure')),
              child: const Icon(Icons.warning),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byIcon(Icons.warning));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));
    expect(find.byType(SnackBar), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);

    await tester.tap(find.byIcon(Icons.warning));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
  });

  for (final (locale, kind, raw, expected) in [
    (
      'zh',
      rust.ErrorKind.permissionDenied,
      'Permission denied from driver',
      '无法打开串口：COM3 — 拒绝访问',
    ),
    (
      'en',
      rust.ErrorKind.openFailed,
      'Access denied (native device initialization diagnostic)',
      'Unable to open serial port: COM3 — Access denied (native device initialization diagnostic)',
    ),
  ]) {
    testWidgets('serial open failure is directly readable in $locale', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(240, 360));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final error = rust.CoreError(
        kind: kind,
        message: 'Summary for diagnostic dialog',
        bytesWritten: 0,
        openPortFailure: rust.OpenPortFailure(portName: 'COM3', reason: raw),
      );
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale(locale),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showErrorNotice(context, error),
                child: const Icon(Icons.warning),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byIcon(Icons.warning));
      await tester.pumpAndSettle();
      final snack = find.byType(SnackBar);
      final text = find.descendant(
        of: snack,
        matching: find.byType(SelectableText),
      );
      final close = find.descendant(
        of: snack,
        matching: find.byType(IconButton),
      );
      expect(tester.widget<SelectableText>(text).data, expected);
      expect(find.byType(SnackBarAction), findsNothing);
      expect(
        tester.getSize(text).height,
        greaterThan(tester.getSize(close).height / 2),
      );
      expect(tester.takeException(), isNull);
      if (locale == 'en') {
        String? copied;
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );
        await tester.tap(text);
        await tester.pump();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        expect(copied, expected);
      }

      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(snack, findsNothing);

      await tester.tap(find.byIcon(Icons.warning));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(snack, findsNothing);
    });
  }

  testWidgets(
    'partial writes keep byte progress and reveal raw diagnostics only on request',
    (tester) async {
      const rawMessage = 'native failure /dev/private-port';
      const error = rust.CoreError(
        kind: rust.ErrorKind.timeout,
        message: rawMessage,
        bytesWritten: 42,
      );
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showErrorNotice(context, error),
                child: const Icon(Icons.warning),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byIcon(Icons.warning));
      await tester.pumpAndSettle();
      final notice = tester
          .widget<SelectableText>(
            find.descendant(
              of: find.byType(SnackBar),
              matching: find.byType(SelectableText),
            ),
          )
          .data!;
      expect(notice, contains('42'));
      expect(notice, matches(RegExp(r'[\u4e00-\u9fff]')));
      expect(notice, isNot(contains(rawMessage)));
      await tester.tap(find.byType(SnackBarAction));
      await tester.pumpAndSettle();
      final diagnostics = tester
          .widget<SelectableText>(
            find.descendant(
              of: find.byType(AlertDialog),
              matching: find.byType(SelectableText),
            ),
          )
          .data!;
      expect(diagnostics, contains(rawMessage));
      expect(diagnostics, contains('42'));
      expect(diagnostics, contains('timeout'));
    },
  );

  testWidgets(
    'startup summaries follow locale without exposing or losing the cause',
    (tester) async {
      final cause = StateError('private migration diagnostic');
      final locale = ValueNotifier(const Locale('zh'));
      addTearDown(locale.dispose);
      await tester.pumpWidget(
        ValueListenableBuilder<Locale>(
          valueListenable: locale,
          builder: (_, value, _) => MaterialApp(
            locale: value,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: StartupFailurePage(
              details: HostStartupException(
                HostFailure.preferenceMigration,
                cause,
              ),
            ),
          ),
        ),
      );
      final chinese = tester
          .widget<SelectableText>(find.byType(SelectableText))
          .data!;
      expect(chinese, matches(RegExp(r'[\u4e00-\u9fff]')));
      expect(chinese, isNot(contains(cause.message)));
      locale.value = const Locale('en');
      await tester.pumpAndSettle();
      final english = tester
          .widget<SelectableText>(find.byType(SelectableText))
          .data!;
      expect(english, isNot(chinese));
      expect(english, isNot(matches(RegExp(r'[\u4e00-\u9fff]'))));
      expect(english, isNot(contains(cause.message)));
      await tester.tap(find.byType(TextButton));
      await tester.pumpAndSettle();
      final diagnostics = tester
          .widget<SelectableText>(
            find.descendant(
              of: find.byType(AlertDialog),
              matching: find.byType(SelectableText),
            ),
          )
          .data!;
      expect(diagnostics, contains(cause.message));
    },
  );
}
