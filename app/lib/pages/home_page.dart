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
    return Scaffold(
      appBar: AppBar(
        title: Text(t.settingsTab.title),
      ),
      body: const SafeArea(
        top: false,
        child: SettingsTab(),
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
        body: SafeArea(
          child: Stack(
            children: [
              const ChatTab(),
              if (_dragAndDropIndicator)
                Container(
                  width: double.infinity,
                  color: Theme.of(context).scaffoldBackgroundColor.withValues(alpha: 0.92),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(Icons.file_download, size: 96),
                      const SizedBox(height: 20),
                      Text(t.sendTab.placeItems, style: Theme.of(context).textTheme.titleLarge),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
