import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:localsend_app/chat/chat_models.dart';
import 'package:localsend_app/chat/chat_provider.dart';
import 'package:localsend_app/chat/chat_tab.dart';
import 'package:localsend_app/config/init.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/pages/home_page_controller.dart';
import 'package:localsend_app/pages/tabs/settings_tab.dart';
import 'package:localsend_app/ui/linksend_motion.dart';
import 'package:refena_flutter/refena_flutter.dart';

enum HomeTab {
  chat(Icons.chat_bubble_rounded),
  receive(Icons.wifi),
  send(Icons.send),
  settings(Icons.settings)
  ;

  const HomeTab(this.icon);

  final IconData icon;

  String get label {
    switch (this) {
      case HomeTab.chat:
        return 'LinkSend';
      case HomeTab.receive:
        return t.receiveTab.title;
      case HomeTab.send:
        return t.sendTab.title;
      case HomeTab.settings:
        return t.settingsTab.title;
    }
  }
}

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    Translations.of(context);
    final glass = LinkSendGlassColors.of(context);
    final theme = Theme.of(context);
    return Scaffold(
      extendBodyBehindAppBar: false,
      appBar: AppBar(
        backgroundColor: glass.glassFillStrong,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        title: Text(
          t.settingsTab.title,
          style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
        ),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Container(height: 1, color: glass.borderColor),
        ),
      ),
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: const Alignment(-0.85, -0.9),
            radius: 1.4,
            colors: [glass.ambientGlow, glass.canvas],
          ),
        ),
        child: const SafeArea(
          top: false,
          child: SettingsTab(),
        ),
      ),
    );
  }
}

class HomePage extends StatefulWidget {
  final HomeTab initialTab;
  final bool appStart;

  const HomePage({
    required this.initialTab,
    required this.appStart,
    super.key,
  });

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with Refena {
  bool _dragAndDropIndicator = false;

  @override
  void initState() {
    super.initState();
    ensureRef((ref) async {
      ref.redux(homePageControllerProvider).dispatch(ChangeTabAction(widget.initialTab));
      await postInit(context, ref, widget.appStart);
    });
  }

  @override
  Widget build(BuildContext context) {
    Translations.of(context);
    final selectedFp = context.watch(chatProvider.select((s) => s.selectedPeerFingerprint));

    return DropTarget(
      // When a peer conversation is open, ChatConversationView handles drag-and-drop directly.
      enable: selectedFp == null,
      onDragEntered: (_) => setState(() => _dragAndDropIndicator = true),
      onDragExited: (_) => setState(() => _dragAndDropIndicator = false),
      onDragDone: (event) async {
        setState(() => _dragAndDropIndicator = false);
        final dirPaths = <String>[];
        final filePaths = <String>[];
        for (final f in event.files) {
          if (f.path.isEmpty) continue;
          if (Directory(f.path).existsSync()) {
            dirPaths.add(f.path);
          } else {
            filePaths.add(f.path);
          }
        }
        final payload = DroppedChatPayload(
          filePaths: filePaths,
          directoryPaths: dirPaths,
        );
        if (!payload.isEmpty) {
          ref.notifier(chatProvider).setPendingSharePayload(payload);
        }
      },
      child: Scaffold(
        body: DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: const Alignment(-0.9, -0.95),
              radius: 1.5,
              colors: [
                LinkSendGlassColors.of(context).ambientGlow,
                LinkSendGlassColors.of(context).canvas,
              ],
            ),
          ),
          child: SafeArea(
            child: Stack(
              children: [
                const ChatTab(),
                if (_dragAndDropIndicator)
                  Positioned.fill(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: LinkSendGlassSurface(
                        enableBlur: true,
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(
                          color: LinkSendGlassColors.of(context).accent.withValues(alpha: 0.7),
                          width: 1.5,
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Container(
                              width: 84,
                              height: 84,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: LinkSendGlassColors.of(context).accent.withValues(alpha: 0.16),
                                border: Border.all(
                                  color: LinkSendGlassColors.of(context).accent.withValues(alpha: 0.45),
                                ),
                              ),
                              child: Icon(
                                Icons.file_download_rounded,
                                size: 44,
                                color: LinkSendGlassColors.of(context).accent,
                              ),
                            ),
                            const SizedBox(height: 18),
                            Text(
                              t.sendTab.placeItems,
                              style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
