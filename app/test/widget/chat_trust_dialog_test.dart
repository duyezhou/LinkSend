import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/chat/chat_models.dart';
import 'package:localsend_app/chat/chat_trust_dialog.dart';

void main() {
  testWidgets('ChatTrustDialog blocks back-button dismissal and closes cleanly via cancelFuture', (tester) async {
    var accepted = 0;
    var declined = 0;
    final abortCompleter = Completer<void>();

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Text('Home')),
      ),
    );

    final request = PendingChatTrustRequest(
      sessionId: 'sess-trust-1',
      senderFingerprint: 'ABCDEF0123456789ABCDEF0123456789',
      senderAlias: 'Sender Laptop',
      senderDeviceModel: 'Windows',
      senderIp: '192.168.1.10',
      previewSummary: '文件：CIJ_9x5_Industrial.ttf',
      onAcceptAndTrust: () async {
        accepted++;
      },
      onDecline: () {
        declined++;
      },
    );

    final dialogFuture = ChatTrustDialog.show(
      tester.element(find.byType(Scaffold)),
      request,
      cancelFuture: abortCompleter.future,
    );
    await tester.pumpAndSettle();

    expect(find.text('首次配对确认（传送与远程）'), findsOneWidget);

    // Attempt system Back / maybePop: PopScope(canPop: false) must prevent silent dismissal.
    await Navigator.of(tester.element(find.byType(Scaffold))).maybePop();
    await tester.pumpAndSettle();
    expect(find.text('首次配对确认（传送与远程）'), findsOneWidget);
    expect(accepted, 0);
    expect(declined, 0);

    // Completing cancelFuture (e.g. sender aborted or watchdog timed out) removes the dialog cleanly.
    abortCompleter.complete();
    await tester.pumpAndSettle();

    expect(find.text('首次配对确认（传送与远程）'), findsNothing);
    expect(await dialogFuture, isNull);
  });

  testWidgets('ChatTrustDialog accept button invokes onAcceptAndTrust and resolves true', (tester) async {
    var accepted = 0;
    var declined = 0;

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Text('Home')),
      ),
    );

    final request = PendingChatTrustRequest(
      sessionId: 'sess-trust-2',
      senderFingerprint: 'ABCDEF0123456789ABCDEF0123456789',
      senderAlias: 'Sender Laptop',
      senderIp: '192.168.1.10',
      previewSummary: 'hello',
      onAcceptAndTrust: () async {
        accepted++;
      },
      onDecline: () {
        declined++;
      },
    );

    final dialogFuture = ChatTrustDialog.show(
      tester.element(find.byType(Scaffold)),
      request,
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('同意并配对'));
    await tester.pumpAndSettle();

    expect(await dialogFuture, isTrue);
    expect(accepted, 1);
    expect(declined, 0);
  });
}
