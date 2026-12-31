import 'dart:ui' show Tristate;

import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/config/theme.dart';
import 'package:localsend_app/model/persistence/color_mode.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/ui/linksend_motion.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

    await tester.pumpWidget(
      MaterialApp(
        theme: getTheme(ColorMode.localsend, Colors.teal, Brightness.dark, null),
        home: const Scaffold(body: Center(child: NumberFlowText('15%'))),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('1'), findsOneWidget);
    expect(find.text('5'), findsOneWidget);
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
              minTouchTarget: 48,
              onCopy: () => copyCount++,
            ),
          ),
        ),
      ),
    );

    final size = tester.getSize(find.byType(MorphCopyButton));
    expect(size.width, greaterThanOrEqualTo(48));
    expect(size.height, greaterThanOrEqualTo(48));

    expect(find.byIcon(Icons.copy_rounded), findsOneWidget);
    await tester.tap(find.byType(MorphCopyButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));

    expect(copyCount, 1);
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 1600));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.copy_rounded), findsOneWidget);
  });

  testWidgets('SpringSwitch toggles via tap and keyboard, reports semantics, and enforces 48dp target', (tester) async {
    final semanticsHandle = tester.ensureSemantics();
    var state = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: getTheme(ColorMode.localsend, Colors.teal, Brightness.dark, null),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => Center(
              child: SpringSwitch(
                label: '启用同步',
                value: state,
                onChanged: (next) => setState(() => state = next),
              ),
            ),
          ),
        ),
      ),
    );

    final size = tester.getSize(find.byType(SpringSwitch));
    expect(size.width, greaterThanOrEqualTo(48));
    expect(size.height, greaterThanOrEqualTo(48));

    final semanticsNode = tester.getSemantics(find.byType(SpringSwitch));
    expect(semanticsNode.label, '启用同步');
    expect(semanticsNode.getSemanticsData().flagsCollection.isToggled, Tristate.isFalse);

    await tester.tap(find.byType(SpringSwitch));
    await tester.pumpAndSettle();
    expect(state, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(state, isFalse);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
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
    semanticsHandle.dispose();
  });

  testWidgets('GlassFilterPill supports keyboard activation and reports selected semantics', (tester) async {
    final semanticsHandle = tester.ensureSemantics();
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: getTheme(ColorMode.localsend, Colors.teal, Brightness.light, null),
        home: Scaffold(
          body: Center(
            child: GlassFilterPill(
              label: const Text('全部'),
              selected: true,
              onTap: () => taps++,
            ),
          ),
        ),
      ),
    );

    final semanticsData = tester.getSemantics(find.byType(GlassFilterPill)).getSemanticsData();
    expect(semanticsData.flagsCollection.isSelected, Tristate.isTrue);
    expect(semanticsData.flagsCollection.isButton, isTrue);

    await tester.tap(find.byType(GlassFilterPill));
    await tester.pumpAndSettle();
    expect(taps, 1);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(taps, 2);
    semanticsHandle.dispose();
  });

  testWidgets('Motion widgets snap instantly when disableAnimations is true', (tester) async {
    var switchValue = false;
    var copied = false;
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: MaterialApp(
          theme: getTheme(ColorMode.localsend, Colors.teal, Brightness.dark, null),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const NumberFlowText('42%'),
                  const LiquidProgressBar(value: 0.5),
                  SpringSwitch(
                    value: switchValue,
                    onChanged: (next) => setState(() => switchValue = next),
                  ),
                  MorphCopyButton(onCopy: () => copied = true),
                  GlassFilterPill(label: const Text('在线'), selected: false, onTap: () {}),
                  TactilePress(onTap: () {}, child: const Text('按压')),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.byType(AnimatedSwitcher), findsOneWidget); // MorphCopyButton only; NumberFlowText skips switcher
    await tester.tap(find.byType(SpringSwitch));
    await tester.pump();
    expect(switchValue, isTrue);

    await tester.tap(find.byType(MorphCopyButton));
    await tester.pump();
    expect(copied, isTrue);
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 1600));
    await tester.pump();
  });

  test('LinkSendGlassColors.fromColorScheme enforces AA light tokens and OLED surfaces', () {
    final lightTheme = getTheme(ColorMode.localsend, Colors.teal, Brightness.light, null);
    final lightGlass = lightTheme.extension<LinkSendGlassColors>()!;
    expect(lightGlass.accent, const Color(0xFF0F766E));
    expect(lightGlass.onlineText, const Color(0xFF047857));
    expect(lightTheme.colorScheme.surface, const Color(0xFFEFF4F9));
    expect(lightTheme.colorScheme.surfaceContainerLow, const Color(0xFFF7FAFC));

    final oledTheme = getTheme(ColorMode.oled, Colors.teal, Brightness.dark, null);
    final oledGlass = oledTheme.extension<LinkSendGlassColors>()!;
    expect(oledGlass.canvas, Colors.black);
    expect(oledGlass.receivedBubbleColor, const Color(0xFF0E131D));

    final customTheme = getTheme(ColorMode.custom, Colors.indigo, Brightness.dark, null);
    final customGlass = customTheme.extension<LinkSendGlassColors>()!;
    expect(customGlass.accent, customTheme.colorScheme.primary);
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

  testWidgets('LinkSendGlassSurface prismRim renders in dark and light themes', (tester) async {
    for (final brightness in [Brightness.dark, Brightness.light]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: getTheme(ColorMode.localsend, Colors.teal, brightness, null),
          home: const Scaffold(
            body: Center(
              child: SizedBox(
                width: 240,
                child: LinkSendGlassSurface(
                  enableBlur: true,
                  prismRim: true,
                  borderRadius: BorderRadius.all(Radius.circular(999)),
                  padding: EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  child: Text('棱镜胶囊'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('棱镜胶囊'), findsOneWidget);
    }
  });

  testWidgets('SlidingSegmentedPill supports tap, keyboard activation, semantics, and 48dp mobile height', (tester) async {
    final semanticsHandle = tester.ensureSemantics();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      var selected = 'all';
      await tester.pumpWidget(
        MaterialApp(
          theme: getTheme(ColorMode.localsend, Colors.teal, Brightness.dark, null),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => Center(
                child: SizedBox(
                  width: 300,
                  child: SlidingSegmentedPill<String>(
                    selectedValue: selected,
                    onChanged: (next) => setState(() => selected = next),
                    options: const [
                      SlidingSegmentOption(value: 'all', label: '全部'),
                      SlidingSegmentOption(value: 'fav', label: '收藏'),
                      SlidingSegmentOption(value: 'work', label: '工作组'),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      final pillSize = tester.getSize(find.byType(SlidingSegmentedPill<String>));
      expect(pillSize.height, greaterThanOrEqualTo(48));

      final allSemantics = tester.getSemantics(find.text('全部')).getSemanticsData();
      expect(allSemantics.flagsCollection.isSelected, Tristate.isTrue);

      await tester.tap(find.text('收藏'));
      await tester.pumpAndSettle();
      expect(selected, 'fav');

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();
      expect(selected, 'all');

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(selected, 'fav');
    } finally {
      debugDefaultTargetPlatformOverride = null;
      semanticsHandle.dispose();
    }
  });

  testWidgets('LiquidProgressRing renders 0.0, 0.5, 1.0, and null cleanly without overflow', (tester) async {
    for (final brightness in [Brightness.dark, Brightness.light]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: getTheme(ColorMode.localsend, Colors.teal, brightness, null),
          home: const Scaffold(
            body: Center(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  LiquidProgressRing(value: 0.0),
                  SizedBox(width: 8),
                  LiquidProgressRing(value: 0.5),
                  SizedBox(width: 8),
                  LiquidProgressRing(value: 1.0),
                  SizedBox(width: 8),
                  LiquidProgressRing(value: null),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(LiquidProgressRing), findsNWidgets(4));
      expect(find.byIcon(Icons.schedule_rounded), findsOneWidget);
      expect(find.text('%'), findsNWidgets(3));
    }
  });

  testWidgets('AsyncStateButton transitions idle -> loading -> done with updated semantics', (tester) async {
    final semanticsHandle = tester.ensureSemantics();
    try {
      var pressed = 0;
      Widget buildButton(AsyncButtonState state) => MaterialApp(
            theme: getTheme(ColorMode.localsend, Colors.teal, Brightness.dark, null),
            home: Scaffold(
              body: Center(
                child: AsyncStateButton(
                  state: state,
                  idleIcon: Icons.content_paste_go_rounded,
                  tooltip: '同步剪贴板',
                  loadingLabel: '正在同步',
                  doneLabel: '已同步',
                  onPressed: () => pressed++,
                ),
              ),
            ),
          );

      await tester.pumpWidget(buildButton(AsyncButtonState.idle));
      expect(tester.getSemantics(find.byType(AsyncStateButton)).label, '同步剪贴板');
      await tester.tap(find.byType(AsyncStateButton));
      expect(pressed, 1);

      await tester.pumpWidget(buildButton(AsyncButtonState.loading));
      await tester.pump();
      expect(tester.getSemantics(find.byType(AsyncStateButton)).label, '正在同步');
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      await tester.pumpWidget(buildButton(AsyncButtonState.done));
      await tester.pumpAndSettle();
      expect(tester.getSemantics(find.byType(AsyncStateButton)).label, '已同步');
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    } finally {
      semanticsHandle.dispose();
    }
  });

  test('PersistenceService persists normalized deduplicated ls_peer_custom_order', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final service = PersistenceService.forTest(prefs);

    expect(service.getPeerCustomOrder(), isEmpty);

    await service.setPeerCustomOrder(['  abc123  ', 'DEF456', 'abc123', '', '   ', 'ghi789']);
    expect(service.getPeerCustomOrder(), ['ABC123', 'DEF456', 'GHI789']);
    expect(prefs.getStringList('ls_peer_custom_order'), ['ABC123', 'DEF456', 'GHI789']);

    await service.setPeerCustomOrder(['DEF456', 'ABC123']);
    expect(service.getPeerCustomOrder(), ['DEF456', 'ABC123']);
  });
}
