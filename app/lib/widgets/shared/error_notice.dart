import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../../src/rust/api.dart' as rust;
import '../../utils/error_messages.dart';

void showErrorNotice(BuildContext context, Object error, {String? message}) {
  final l10n = AppLocalizations.of(context);
  String? openMessage;
  if (message == null && error is rust.CoreError) {
    final failure = error.openPortFailure;
    if (failure != null) {
      final reason = switch (error.kind) {
        rust.ErrorKind.portNotFound => l10n.errorPortNotFound,
        rust.ErrorKind.permissionDenied => l10n.openPortAccessDenied,
        rust.ErrorKind.unsupportedConfiguration =>
          l10n.errorUnsupportedConfiguration,
        _ => failure.reason,
      };
      openMessage = l10n.cannotOpenSerialPort(failure.portName, reason);
    }
  }
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      persist: false,
      showCloseIcon: true,
      content: SelectableText(
        openMessage ?? message ?? localizedError(l10n, error),
      ),
      action: openMessage == null
          ? SnackBarAction(
              label: l10n.diagnosticDetails,
              onPressed: () => showErrorDetails(context, error),
            )
          : null,
    ),
  );
}

Future<void> showErrorDetails(BuildContext context, Object error) {
  final l10n = AppLocalizations.of(context);
  return showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(l10n.diagnosticDetails),
      content: SizedBox(
        width: 640,
        child: SingleChildScrollView(
          child: SelectableText(errorDiagnostics(error)),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.close),
        ),
      ],
    ),
  );
}
