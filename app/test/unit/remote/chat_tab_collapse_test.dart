import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/chat/chat_bubble.dart';
import 'package:localsend_app/chat/chat_conversation_view.dart';
import 'package:localsend_app/chat/chat_models.dart';
import 'package:localsend_app/chat/chat_provider.dart';
import 'package:localsend_app/chat/chat_storage.dart';
import 'package:localsend_app/chat/chat_tab.dart';
import 'package:localsend_app/model/state/nearby_devices_state.dart';
import 'package:localsend_app/pages/about/about_page.dart';
import 'package:localsend_app/pages/donation/donation_page.dart';
import 'package:localsend_app/provider/favorites_provider.dart';
import 'package:localsend_app/provider/local_ip_provider.dart';
import 'package:localsend_app/provider/logging/discovery_logs_provider.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/provider/network/scan_facade.dart';
import 'package:localsend_isolates/isolate.dart';
import 'package:refena_flutter/refena_flutter.dart';

class _MemChatStorage extends ChatStorage {
  Map<String, ChatPeer> storedPeers = {
    '1E74CC39B18D8A86A2DB76EDA9CD925A54788AF28FA98A5A59B1423BB9704A57': const ChatPeer(
      fingerprint: '1E74CC39B18D8A86A2DB76EDA9CD925A54788AF28FA98A5A59B1423BB9704A57',
      alias: '不错的胡萝卜',
      lastIp: '172.16.33.119',
      trusted: true,
    ),
  };

  @override
  Future<Map<String, ChatPeer>> loadPeers() async => storedPeers;

  @override
  Future<void> savePeers(Map<String, ChatPeer> peers) async {
    storedPeers = Map.of(peers);
  }

  Map<String, List<ChatMessage>> storedMessages = {};

  @override
  Future<List<ChatMessage>> loadMessages(String peerFingerprint) async => storedMessages[peerFingerprint] ?? [];

  @override
  Future<void> saveMessages(String peerFingerprint, List<ChatMessage> messages) async {
    storedMessages[peerFingerprint] = List.of(messages);
  }
}

class _FakeNearbyService extends NearbyDevicesService {
  _FakeNearbyService() : super(isolateController: _DummyIsolate(), favoriteService: _DummyFav(), discoveryLogs: _DummyLog());
}

class _DummyIsolate extends Fake implements IsolateController {}
class _DummyFav extends Fake implements FavoritesService {}
class _DummyLog extends Fake implements DiscoveryLogger {}

class _NoopSmartScan extends StartSmartScan {
  @override
  Future<void> reduce() async {}
}

void main() {
  testWidgets('clicking peer in ChatTab collapses rail to 60dp and opens conversation, with expand/collapse toggle', (tester) async {
    tester.view.physicalSize = const Size(1125, 750);
    tester.view.devicePixelRatio = 1.25;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final memStorage = _MemChatStorage();
    final container = RefenaContainer(
      overrides: [
        chatProvider.overrideWithNotifier((ref) => ChatService(storage: memStorage)),
        nearbyDevicesProvider.overrideWithInitialState(
          notifier: (ref) => _FakeNearbyService(),
          initialState: const NearbyDevicesState(
            runningFavoriteScan: false,
            runningIps: {},
            devices: {},
            signalingDevices: {},
          ),
        ),
      ],
    );
    await container.notifier(chatProvider).initialize();

    await tester.pumpWidget(
      RefenaScope.withContainer(
        container: container,
        child: const MaterialApp(
          home: Scaffold(
            body: ChatTab(),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));

    // Before clicking: full peer list shown, no ChatConversationView yet
    expect(find.byType(ChatConversationView), findsNothing);
    expect(find.byTooltip('展开对话列表'), findsNothing);

    // Click peer -> immediately collapses to 60dp icon strip and mounts ChatConversationView!
    await tester.tap(find.text('不错的胡萝卜'));
    await tester.pumpAndSettle();

    expect(find.byType(ChatConversationView), findsOneWidget);
    expect(find.byTooltip('展开对话列表'), findsOneWidget);
    expect(find.text('不'), findsOneWidget);

    // Click expand toggle -> expands peer list alongside ChatConversationView
    await tester.tap(find.byTooltip('展开对话列表'));
    await tester.pumpAndSettle();

    expect(find.byTooltip('收起对话列表'), findsOneWidget);
    expect(find.byType(ChatConversationView), findsOneWidget);

    // Click collapse chevron -> collapses back to 60dp icon strip
    await tester.tap(find.byTooltip('收起对话列表'));
    await tester.pumpAndSettle();

    expect(find.byTooltip('展开对话列表'), findsOneWidget);

    // Expand again, long-press peer to delete contact & history
    await tester.tap(find.byTooltip('展开对话列表'));
    await tester.pumpAndSettle();

    await tester.longPress(find.text('不错的胡萝卜').first);
    await tester.pumpAndSettle();
    expect(find.text('删除该联系人及聊天记录'), findsOneWidget);

    await tester.tap(find.text('删除该联系人及聊天记录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();

    expect(container.read(chatProvider).peers.containsKey('1E74CC39B18D8A86A2DB76EDA9CD925A54788AF28FA98A5A59B1423BB9704A57'), isFalse);
  });

  testWidgets('right-clicking received image ChatBubble opens context menu with copy, save, save-as, and delete', (tester) async {
    late Directory tmpDir;
    late File imgFile;
    await tester.runAsync(() async {
      tmpDir = await Directory.systemTemp.createTemp('linksend_bubble_test');
      imgFile = File('${tmpDir.path}/sample.png');
      await imgFile.writeAsBytes([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
        0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
        0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
        0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
        0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
        0x42, 0x60, 0x82,
      ]);
    });
    addTearDown(() async {
      if (tmpDir.existsSync()) {
        tmpDir.deleteSync(recursive: true);
      }
    });

    var deletedCalled = false;
    final msg = ChatMessage(
      id: 'm1',
      peerFingerprint: 'PEER1',
      direction: ChatMessageDirection.received,
      type: ChatMessageType.image,
      fileName: 'sample.png',
      filePath: imgFile.path,
      fileSize: 67,
      status: ChatMessageStatus.sent,
      progress: 1.0,
      createdAt: DateTime.now().toUtc(),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatBubble(
            message: msg,
            onDelete: ({required deleteLocalFile}) async {
              deletedCalled = true;
            },
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('sample.png'), buttons: kSecondaryMouseButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('复制图片'), findsOneWidget);
    expect(find.text('保存图片'), findsOneWidget);
    expect(find.text('另存为...'), findsOneWidget);
    expect(find.text('删除记录'), findsOneWidget);

    await tester.tap(find.text('删除记录'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(deletedCalled, isTrue);
  });

  testWidgets('ChatTab omits main-screen autostart toggle, and AboutPage/PrivacyPolicyPage/DonationPage render LinkSend info and QR', (tester) async {
    tester.view.physicalSize = const Size(1125, 750);
    tester.view.devicePixelRatio = 1.25;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final memStorage = _MemChatStorage();
    final container = RefenaContainer(
      overrides: [
        chatProvider.overrideWithNotifier((ref) => ChatService(storage: memStorage)),
        nearbyDevicesProvider.overrideWithInitialState(
          notifier: (ref) => _FakeNearbyService(),
          initialState: const NearbyDevicesState(
            runningFavoriteScan: false,
            runningIps: {},
            devices: {},
            signalingDevices: {},
          ),
        ),
      ],
    );

    await tester.pumpWidget(
      RefenaScope.withContainer(
        container: container,
        child: const MaterialApp(
          home: Scaffold(body: ChatTab()),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    // Main screen must not show autostart switch/icon anymore
    expect(find.text('开机自动启动'), findsNothing);
    expect(find.byIcon(Icons.power_settings_new_rounded), findsNothing);

    // Verify AboutPage
    await tester.pumpWidget(
      RefenaScope.withContainer(
        container: container,
        child: const MaterialApp(home: AboutPage()),
      ),
    );
    await tester.pump();
    expect(find.text('关于 LinkSend'), findsOneWidget);
    expect(find.textContaining('LinkSend Project · Luke'), findsOneWidget);

    // Verify PrivacyPolicyPage
    await tester.pumpWidget(
      const MaterialApp(home: PrivacyPolicyPage()),
    );
    await tester.pump();
    expect(find.text('隐私政策与安全说明'), findsOneWidget);

    // Verify DonationPage with WeChat QR image
    await tester.pumpWidget(
      const MaterialApp(home: DonationPage()),
    );
    await tester.pump();
    expect(find.text('支持 LinkSend'), findsOneWidget);
    expect(find.text('微信扫一扫 · 赞赏支持开发者'), findsOneWidget);
  });

  test('resolveSaveAsDestinationPath appends original extension when user renames without suffix', () {
    expect(
      resolveSaveAsDestinationPath(chosenPath: r'D:\报销\水平仪', defaultExtension: '.jpg'),
      equals(r'D:\报销\水平仪.jpg'),
    );
    expect(
      resolveSaveAsDestinationPath(chosenPath: r'D:\报销\水平仪.', defaultExtension: 'jpg'),
      equals(r'D:\报销\水平仪.jpg'),
    );
    expect(
      resolveSaveAsDestinationPath(chosenPath: r'D:\报销\水平仪.jpg', defaultExtension: '.jpg'),
      equals(r'D:\报销\水平仪.jpg'),
    );
    expect(
      resolveSaveAsDestinationPath(chosenPath: r'D:\报销\水平仪.png', defaultExtension: '.jpg'),
      equals(r'D:\报销\水平仪.png'),
    );
  });

  test('buildSmartSubnetTargets excludes Tailscale CGNAT, prioritizes peer /24 in Wave 1, and expands /20 in Wave 2', () {
    expect(isBroadcastableLanIpv4('100.70.63.24'), isFalse);
    expect(isBroadcastableLanIpv4('198.18.0.1'), isFalse);
    expect(isBroadcastableLanIpv4('172.16.32.37'), isTrue);

    final targets = buildSmartSubnetTargets(
      localIps: ['172.16.32.37', '100.70.63.24'],
      knownPeerIps: ['172.16.33.119'],
    );

    expect(targets.wave1Subnets, equals(['172.16.32.37', '172.16.33.1']));
    expect(targets.wave2WideSubnets.length, equals(14)); // 32..47 = 16 blocks minus .32 and .33 already in wave1
    expect(targets.wave2WideSubnets.first, equals('172.16.34.1'));
    expect(targets.wave2WideSubnets.last, equals('172.16.47.1'));
  });

  testWidgets('opening ChatConversationView with 35 long/mixed messages immediately displays the latest message at bottom', (tester) async {
    tester.view.physicalSize = const Size(900, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const peerFp = '1E74CC39B18D8A86A2DB76EDA9CD925A54788AF28FA98A5A59B1423BB9704A57';
    final memStorage = _MemChatStorage();
    memStorage.storedMessages[peerFp] = List.generate(
      35,
      (i) => ChatMessage(
        id: 'msg_$i',
        peerFingerprint: peerFp,
        direction: i.isEven ? ChatMessageDirection.received : ChatMessageDirection.sent,
        type: ChatMessageType.text,
        text: '历史消息内容编号 #$i — ${List.filled((i % 4) + 1, '测试多行高度文本段落').join(' ')}',
        status: ChatMessageStatus.sent,
        progress: 1.0,
        createdAt: DateTime.utc(2026, 12, 6, 9, i),
      ),
    );

    final container = RefenaContainer(
      overrides: [
        chatProvider.overrideWithNotifier((ref) => ChatService(storage: memStorage)),
        nearbyDevicesProvider.overrideWithInitialState(
          notifier: (ref) => _FakeNearbyService(),
          initialState: const NearbyDevicesState(
            runningFavoriteScan: false,
            runningIps: {},
            devices: {},
            signalingDevices: {},
          ),
        ),
      ],
    );

    await container.notifier(chatProvider).initialize();
    await container.notifier(chatProvider).selectPeer(peerFp);

    await tester.pumpWidget(
      RefenaScope.withContainer(
        container: container,
        child: const MaterialApp(
          home: Scaffold(
            body: ChatConversationView(peerFingerprint: peerFp),
          ),
        ),
      ),
    );
    await tester.pump();

    // Newest message (#34) MUST be immediately visible at the bottom on the very first frame, while #0 is off-screen above
    expect(find.textContaining('历史消息内容编号 #34'), findsOneWidget);
    expect(find.textContaining('历史消息内容编号 #0 —'), findsNothing);
  });
}
