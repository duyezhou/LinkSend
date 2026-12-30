import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/config/theme.dart';
import 'package:localsend_app/model/persistence/color_mode.dart';
import 'package:localsend_app/ui/linksend_motion.dart';

void main() {
  testWidgets('NumberFlowText renders initial value and animates updates cleanly', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: getTheme(ColorMode.localsend, Colors.teal, Brightness.dark, null),
        home: const Scaffold(body: Center(child: NumberFlowText('12%'))),
      ),
    );
    expect(find.text('1'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('%'), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        theme: getTheme(ColorMode.localsend, Colors.teal, Brightness.dark, null),
        home: const Scaffold(body: Center(child: NumberFlowText('87%'))),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('8'), findsOneWidget);
    expect(find.text('7'), findsOneWidget);
    expect(find.text('%'), findsOneWidget);
  });

  testWidgets('MorphCopyButton invokes callback, shows check icon, and resets cleanly', (tester) async {
    var copyCount = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: getTheme(ColorMode.localsend, Colors.teal, Brightness.dark, null),
        home: Scaffold(
          body: Center(
            child: MorphCopyButton(
              onCopy: () => copyCount++,
            ),
          ),
        ),
      ),
    );

    expect(find.byIcon(Icons.copy_rounded), findsOneWidget);
    await tester.tap(find.byType(MorphCopyButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(copyCount, 1);
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 1600));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.copy_rounded), findsOneWidget);
  });

  testWidgets('SpringSwitch toggles value on tap and respects disabled state', (tester) async {
    var state = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: getTheme(ColorMode.localsend, Colors.teal, Brightness.dark, null),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => Center(
              child: SpringSwitch(
                value: state,
                onChanged: (next) => setState(() => state = next),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byType(SpringSwitch));
    await tester.pumpAndSettle();
    expect(state, isTrue);

    await tester.pumpWidget(
      MaterialApp(
        theme: getTheme(ColorMode.localsend, Colors.teal, Brightness.dark, null),
        home: const Scaffold(
          body: Center(
            child: SpringSwitch(
              value: false,
              onChanged: null,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byType(SpringSwitch));
    await tester.pumpAndSettle();
    expect(find.byType(SpringSwitch), findsOneWidget);
  });

  testWidgets('LiquidProgressBar and LinkSendGlassSurface render in dark and light themes', (tester) async {
    for (final brightness in [Brightness.dark, Brightness.light]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: getTheme(ColorMode.localsend, Colors.teal, brightness, null),
          home: const Scaffold(
            body: Center(
              child: SizedBox(
                width: 280,
                child: LinkSendGlassSurface(
                  enableBlur: true,
                  padding: EdgeInsets.all(16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      LiquidProgressBar(value: 0.65),
                      SizedBox(height: 12),
                      LiquidProgressBar(value: null),
                      SizedBox(height: 12),
                      OnlineStatusDot(online: true),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(LiquidProgressBar), findsNWidgets(2));
      expect(find.byType(OnlineStatusDot), findsOneWidget);
    }
  });
}
