import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/chat/chat_models.dart';
import 'package:localsend_app/chat/chat_provider.dart';
import 'package:localsend_app/chat/chat_storage.dart';
import 'package:localsend_app/model/cross_file.dart';
import 'package:localsend_app/model/persistence/favorite_device.dart';
import 'package:localsend_app/model/state/server/server_state.dart';
import 'package:localsend_app/model/state/settings_state.dart';
import 'package:localsend_app/provider/device_info_provider.dart';
import 'package:localsend_app/provider/favorites_provider.dart';
import 'package:localsend_app/provider/http_provider.dart';
import 'package:localsend_app/provider/network/server/controller/receive_controller.dart';
import 'package:localsend_app/provider/network/server/server_utils.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_isolates/isolate.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/model/device_info_result.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:localsend_isolates/model/session_status.dart';
import 'package:localsend_isolates/rust/api/cancel.dart';
import 'package:localsend_isolates/rust/api/http.dart';
import 'package:localsend_isolates/rust/api/model.dart' as rust_model;
import 'package:localsend_isolates/rust/api/server.dart' as rust_server;
import 'package:localsend_isolates/rust/frb_generated.dart';
import 'package:localsend_isolates/util/notification_strings.dart';
import 'package:localsend_isolates/util/transfer_notification.dart';
import 'package:refena_flutter/refena_flutter.dart';

import '../../mocks.mocks.dart';

class _ActionRecorder extends RefenaObserver {
  final actions = <Object>[];

  @override
  void handleEvent(RefenaEvent event) {
    if (event is ActionDispatchedEvent) {
      actions.add(event.action);
    }
  }
}

class _SyncState extends Fake implements SyncState {}

class _TestSettings extends Fake implements SettingsState {
  final String dest;

  _TestSettings(this.dest);

  @override
  String? get destination => dest;

  @override
  bool get saveToGallery => false;

  @override
  bool get quickSave => false;

  @override
  bool get quickSaveFromFavorites => false;

  @override
  bool get receiveViaLinkAutoAccept => false;
}

class _TestSettingsService extends SettingsService {
  final String dest;

  _TestSettingsService(super.persistence, this.dest);

  @override
  SettingsState init() => _TestSettings(dest);
}

class _TestFavoritesService extends FavoritesService {
  _TestFavoritesService(super.persistence);

  @override
  List<FavoriteDevice> init() => const [];
}

class _TrackedCancellationToken extends Fake implements RsCancellationToken {
  bool cancelled = false;

  @override
  void cancel() {
    cancelled = true;
  }
}

class _RustLibApi extends Fake implements RustLibApi {
  final createdTokens = <_TrackedCancellationToken>[];

  @override
  RsCancellationToken crateApiCancelCreateCancellationToken() {
    final token = _TrackedCancellationToken();
    createdTokens.add(token);
    return token;
  }
}

class _MockHttpClient extends Fake implements RsHttpClient {
  Future<PrepareUploadResult> Function(
    rust_model.PrepareUploadRequestDto payload,
    RsCancellationToken cancelToken,
  )? onPrepareUpload;

  int prepareUploadCalls = 0;
  final canceledSessions = <String>[];

  @override
  Future<PrepareUploadResult> prepareUpload({
    required rust_model.ProtocolType protocol,
    required String ip,
    required int port,
    required rust_model.PrepareUploadRequestDto payload,
    String? publicKey,
    String? pin,
    required RsCancellationToken cancelToken,
  }) async {
    prepareUploadCalls++;
    final handler = onPrepareUpload;
    if (handler == null) {
      return const PrepareUploadResult(statusCode: 204, response: null);
    }
    return handler(payload, cancelToken);
  }

  @override
  Future<void> cancel({
    required rust_model.ProtocolType protocol,
    required String ip,
    required int port,
    required String sessionId,
  }) async {
    canceledSessions.add(sessionId);
  }
}

class _MockHttpClientCollection extends Fake implements HttpClientCollection {
  final RsHttpClient client;

  _MockHttpClientCollection(this.client);

  @override
  RsHttpClient pinnedTo(String fingerprint) => client;
}

Device _device({
  required String fingerprint,
  String alias = 'Peer PC',
  String ip = '192.168.10.20',
}) {
  return Device(
    signalingId: null,
    ip: ip,
    version: '2.2',
    port: 53317,
    https: true,
    fingerprint: fingerprint,
    alias: alias,
    deviceModel: 'Windows',
    deviceType: DeviceType.desktop,
    download: false,
    channels: const [],
  );
}

CrossFile _sampleFile({String name = 'CIJ_9x5_Industrial.ttf', int size = 32358}) {
  return CrossFile(
    name: name,
    fileType: FileType.other,
    size: size,
    thumbnail: null,
    asset: null,
    path: null,
    bytes: List<int>.filled(16, 42),
    lastModified: null,
    lastAccessed: null,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _RustLibApi rustApi;

  setUpAll(() {
    rustApi = _RustLibApi();
    RustLib.initMock(api: rustApi);
    TransferNotification.init(
      NotificationStrings(
        titleSending: 'Sending',
        titleReceiving: 'Receiving',
        remainingTimeMinutes: ({required Object m, required Object ss}) => '$m:$ss',
        remainingTimeLong: ({required num h, required num m}) => '${h}h ${m}m',
      ),
    );
  });

  group('ChatService 409 deadlock prevention & recovery', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('linksend_409_test_');
      rustApi.createdTokens.clear();
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('cancels remote session when file upload fails so receiver does not deadlock in 409', () async {
      final client = _MockHttpClient();
      String? preparedFileId;
      client.onPrepareUpload = (payload, _) async {
        final fileId = payload.files.keys.single;
        preparedFileId = fileId;
        return PrepareUploadResult(
          statusCode: 200,
          response: rust_model.PrepareUploadResponseDto(
            sessionId: 'remote-sess-fail',
            files: {fileId: 'tok-1'},
          ),
        );
      };

      final container = RefenaContainer(
        overrides: [
          chatProvider.overrideWithNotifier(
            (_) => ChatService(
              storage: ChatStorage(baseDir: tempDir),
              prepareUploadTimeoutTrusted: const Duration(milliseconds: 200),
              busyRetryDelay: const Duration(milliseconds: 10),
            ),
          ),
          httpProvider.overrideWithBuilder((_) => _MockHttpClientCollection(client)),
          deviceFullInfoProvider.overrideWithBuilder((_) => _device(fingerprint: 'SELF_FP', alias: 'Sender PC')),
          parentIsolateProvider.overrideWithReducer(
            notifier: (_) => IsolateController(initialState: ParentIsolateState.initial(_SyncState())),
            reducer: {
              IsolateHttpUploadFilesAction: (state) {
                final fileId = preparedFileId!;
                return (
                  state,
                  IsolateHttpUploadActionResult(
                    taskId: 1,
                    events: Stream<HttpUploadEvent>.fromIterable([
                      HttpUploadFileStartedEvent(fileId: fileId),
                      HttpUploadFileFailedEvent(fileId: fileId, error: 'HTTP 403 Invalid token or IP address'),
                    ]),
                  ),
                );
              },
            },
          ),
        ],
      );
      addTearDown(container.disposeContainer);

      final chat = container.notifier(chatProvider);
      await chat.initialize();

      await chat.sendFiles(
        target: _device(fingerprint: 'TARGET_FP'),
        files: [_sampleFile()],
      );

      final msg = container.read(chatProvider).messagesByPeer['TARGET_FP']!.single;
      expect(msg.status, ChatMessageStatus.failed);
      expect(msg.errorMessage, contains('403'));
      expect(client.canceledSessions, ['remote-sess-fail']);
    });

    test('cancels remote session when receiver returns 200 OK with no accepted file tokens', () async {
      final client = _MockHttpClient();
      client.onPrepareUpload = (_, _) async => const PrepareUploadResult(
        statusCode: 200,
        response: rust_model.PrepareUploadResponseDto(
          sessionId: 'remote-sess-empty',
          files: {},
        ),
      );

      final container = RefenaContainer(
        overrides: [
          chatProvider.overrideWithNotifier((_) => ChatService(storage: ChatStorage(baseDir: tempDir))),
          httpProvider.overrideWithBuilder((_) => _MockHttpClientCollection(client)),
          deviceFullInfoProvider.overrideWithBuilder((_) => _device(fingerprint: 'SELF_FP')),
        ],
      );
      addTearDown(container.disposeContainer);

      final chat = container.notifier(chatProvider);
      await chat.initialize();

      await chat.sendFiles(
        target: _device(fingerprint: 'TARGET_FP'),
        files: [_sampleFile()],
      );

      final msg = container.read(chatProvider).messagesByPeer['TARGET_FP']!.single;
      expect(msg.status, ChatMessageStatus.failed);
      expect(msg.errorMessage, '对方跳过了此文件');
      expect(client.canceledSessions, ['remote-sess-empty']);
    });

    test('retries once automatically on transient HTTP 409 for already-trusted peer', () async {
      final client = _MockHttpClient();
      client.onPrepareUpload = (_, _) async {
        if (client.prepareUploadCalls == 1) {
          throw const RsHttpClientError.statusCode(status: 409, message: 'Blocked by another session');
        }
        return const PrepareUploadResult(statusCode: 204, response: null);
      };

      final container = RefenaContainer(
        overrides: [
          chatProvider.overrideWithNotifier(
            (_) => ChatService(
              storage: ChatStorage(baseDir: tempDir),
              busyRetryDelay: const Duration(milliseconds: 10),
            ),
          ),
          httpProvider.overrideWithBuilder((_) => _MockHttpClientCollection(client)),
          deviceFullInfoProvider.overrideWithBuilder((_) => _device(fingerprint: 'SELF_FP')),
        ],
      );
      addTearDown(container.disposeContainer);

      final chat = container.notifier(chatProvider);
      await chat.initialize();
      await chat.setPeerTrusted(fingerprint: 'TARGET_FP', trusted: true, alias: 'Receiver PC');

      await chat.sendTextOrLink(
        target: _device(fingerprint: 'TARGET_FP'),
        rawText: 'hello after transient 409',
      );

      expect(client.prepareUploadCalls, 2);
      final msg = container.read(chatProvider).messagesByPeer['TARGET_FP']!.single;
      expect(msg.status, ChatMessageStatus.sent);
      expect(msg.errorMessage, isNull);
    });

    test('times out hanging prepareUpload, cancels token, and cancels late 200 OK session', () async {
      final lateCompleter = Completer<PrepareUploadResult>();
      final client = _MockHttpClient();
      client.onPrepareUpload = (_, _) => lateCompleter.future;

      final container = RefenaContainer(
        overrides: [
          chatProvider.overrideWithNotifier(
            (_) => ChatService(
              storage: ChatStorage(baseDir: tempDir),
              prepareUploadTimeoutTrusted: const Duration(milliseconds: 40),
            ),
          ),
          httpProvider.overrideWithBuilder((_) => _MockHttpClientCollection(client)),
          deviceFullInfoProvider.overrideWithBuilder((_) => _device(fingerprint: 'SELF_FP')),
        ],
      );
      addTearDown(container.disposeContainer);

      final chat = container.notifier(chatProvider);
      await chat.initialize();
      await chat.setPeerTrusted(fingerprint: 'TARGET_FP', trusted: true, alias: 'Receiver PC');

      await chat.sendFiles(
        target: _device(fingerprint: 'TARGET_FP'),
        files: [_sampleFile()],
      );

      final msg = container.read(chatProvider).messagesByPeer['TARGET_FP']!.single;
      expect(msg.status, ChatMessageStatus.failed);
      expect(msg.errorMessage, '发送超时：对方未响应，请重试');
      expect(rustApi.createdTokens.last.cancelled, isTrue);

      // Simulate a late 200 OK arriving right after local timeout.
      lateCompleter.complete(
        const PrepareUploadResult(
          statusCode: 200,
          response: rust_model.PrepareUploadResponseDto(sessionId: 'late-sess-409', files: {'id': 'tok'}),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(client.canceledSessions, ['late-sess-409']);
    });

    test('uploads or cancels >16KB text message when legacy receiver returns 200 OK', () async {
      final client = _MockHttpClient();
      var shouldFailUpload = false;
      String? preparedFileId;
      client.onPrepareUpload = (payload, _) async {
        final fileId = payload.files.keys.single;
        preparedFileId = fileId;
        return PrepareUploadResult(
          statusCode: 200,
          response: rust_model.PrepareUploadResponseDto(
            sessionId: shouldFailUpload ? 'long-text-fail' : 'long-text-ok',
            files: {fileId: 'tok-txt'},
          ),
        );
      };

      final container = RefenaContainer(
        overrides: [
          chatProvider.overrideWithNotifier((_) => ChatService(storage: ChatStorage(baseDir: tempDir))),
          httpProvider.overrideWithBuilder((_) => _MockHttpClientCollection(client)),
          deviceFullInfoProvider.overrideWithBuilder((_) => _device(fingerprint: 'SELF_FP')),
          parentIsolateProvider.overrideWithReducer(
            notifier: (_) => IsolateController(initialState: ParentIsolateState.initial(_SyncState())),
            reducer: {
              IsolateHttpUploadFilesAction: (state) {
                final fileId = preparedFileId!;
                return (
                  state,
                  IsolateHttpUploadActionResult(
                    taskId: 2,
                    events: Stream<HttpUploadEvent>.fromIterable([
                      if (shouldFailUpload)
                        HttpUploadFileFailedEvent(fileId: fileId, error: 'network error')
                      else
                        HttpUploadFileFinishedEvent(fileId: fileId),
                    ]),
                  ),
                );
              },
            },
          ),
        ],
      );
      addTearDown(container.disposeContainer);

      final chat = container.notifier(chatProvider);
      await chat.initialize();

      final bigText = 'A' * 20000;
      await chat.sendTextOrLink(target: _device(fingerprint: 'TARGET_FP'), rawText: bigText);
      expect(container.read(chatProvider).messagesByPeer['TARGET_FP']!.last.status, ChatMessageStatus.sent);
      expect(client.canceledSessions, isEmpty);

      shouldFailUpload = true;
      await chat.sendTextOrLink(target: _device(fingerprint: 'TARGET_FP'), rawText: bigText);
      expect(container.read(chatProvider).messagesByPeer['TARGET_FP']!.last.status, ChatMessageStatus.failed);
      expect(client.canceledSessions, ['long-text-fail']);
    });
  });

  group('ReceiveController chat watchdog & large wire text handling', () {
    late Directory tempDir;
    const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('linksend_recv_test_');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        pathProviderChannel,
        (call) async {
          if (call.method == 'getTemporaryDirectory' || call.method == 'getApplicationSupportDirectory') {
            return tempDir.path;
          }
          return tempDir.path;
        },
      );
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        pathProviderChannel,
        null,
      );
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('watchdog auto-cancels stalled silent chat receive session and fails stuck bubble', () async {
      final client = _MockHttpClient();
      final recorder = _ActionRecorder();

      final container = RefenaContainer(
        observers: [recorder],
        overrides: [
          chatProvider.overrideWithNotifier((_) => ChatService(storage: ChatStorage(baseDir: tempDir))),
          settingsProvider.overrideWithNotifier((_) => _TestSettingsService(MockPersistenceService(), tempDir.path)),
          favoritesProvider.overrideWithNotifier((_) => _TestFavoritesService(MockPersistenceService())),
          httpProvider.overrideWithBuilder((_) => _MockHttpClientCollection(client)),
          deviceInfoProvider.overrideWithBuilder(
            (_) => DeviceInfoResult(
              deviceType: DeviceType.desktop,
              deviceModel: 'Windows',
              androidSdkInt: null,
            ),
          ),
          parentIsolateProvider.overrideWithReducer(
            notifier: (_) => IsolateController(initialState: ParentIsolateState.initial(_SyncState())),
            reducer: {
              IsolateHttpServerPrepareUploadDecisionAction: null,
              IsolateHttpServerCancelSessionAction: null,
            },
          ),
        ],
      );
      addTearDown(container.disposeContainer);

      final chat = container.notifier(chatProvider);
      await chat.initialize();
      await chat.setPeerTrusted(fingerprint: 'SENDER_FP', trusted: true, alias: 'Sender PC');

      ServerState? serverState = const ServerState(
        alias: 'Receiver PC',
        port: 53317,
        https: true,
        session: null,
        web: null,
      );
      final controller = ReceiveController(
        ServerUtils(
          refFunc: () => container,
          getState: () => serverState!,
          getStateOrNull: () => serverState,
          setState: (builder) => serverState = builder(serverState),
        ),
        chatIdleTimeout: const Duration(milliseconds: 60),
      );

      await controller.onPrepareUpload(
        HttpServerPrepareUploadEvent(
          sessionId: 'stalled-sess-1',
          ip: '192.168.10.21',
          info: const rust_server.RegisterDtoV2(
            alias: 'Sender PC',
            version: '2.2',
            deviceModel: 'Windows',
            deviceType: rust_model.DeviceType.desktop,
            fingerprint: 'SENDER_FP',
            port: 53317,
            protocol: rust_model.ProtocolType.https,
            download: false,
          ),
          senderFingerprint: 'SENDER_FP',
          files: {
            'file-1': rust_model.FileDto(
              id: 'file-1',
              fileName: 'CIJ_9x5_Industrial.ttf',
              size: BigInt.from(32358),
              fileType: 'application/octet-stream',
            ),
          },
        ),
      );

      expect(serverState?.session?.status, SessionStatus.sending);
      final decisions = recorder.actions.whereType<IsolateHttpServerPrepareUploadDecisionAction>().toList();
      expect(decisions.single.config?.fileNameMap, {'file-1': 'CIJ_9x5_Industrial.ttf'});
      expect(container.read(chatProvider).messagesByPeer['SENDER_FP']!.single.status, ChatMessageStatus.sending);

      // Wait for watchdog to expire without any upload arriving.
      await Future<void>.delayed(const Duration(milliseconds: 120));

      final cancelledServerSessions = recorder.actions
          .whereType<IsolateHttpServerCancelSessionAction>()
          .map((a) => a.sessionId)
          .toList();
      expect(cancelledServerSessions, ['stalled-sess-1']);
      expect(serverState?.session, isNull);
      final msg = container.read(chatProvider).messagesByPeer['SENDER_FP']!.single;
      expect(msg.status, ChatMessageStatus.failed);
      expect(msg.errorMessage, '接收超时，已自动释放连接');
    });

    test('decodes >16KB chat wire envelope inline with empty accept map (204) instead of Active session', () async {
      final recorder = _ActionRecorder();

      final container = RefenaContainer(
        observers: [recorder],
        overrides: [
          chatProvider.overrideWithNotifier((_) => ChatService(storage: ChatStorage(baseDir: tempDir))),
          settingsProvider.overrideWithNotifier((_) => _TestSettingsService(MockPersistenceService(), tempDir.path)),
          favoritesProvider.overrideWithNotifier((_) => _TestFavoritesService(MockPersistenceService())),
          deviceInfoProvider.overrideWithBuilder(
            (_) => DeviceInfoResult(
              deviceType: DeviceType.desktop,
              deviceModel: 'Windows',
              androidSdkInt: null,
            ),
          ),
          parentIsolateProvider.overrideWithReducer(
            notifier: (_) => IsolateController(initialState: ParentIsolateState.initial(_SyncState())),
            reducer: {
              IsolateHttpServerPrepareUploadDecisionAction: null,
            },
          ),
        ],
      );
      addTearDown(container.disposeContainer);

      final chat = container.notifier(chatProvider);
      await chat.initialize();
      await chat.setPeerTrusted(fingerprint: 'SENDER_FP', trusted: true, alias: 'Sender PC');

      ServerState? serverState = const ServerState(
        alias: 'Receiver PC',
        port: 53317,
        https: true,
        session: null,
        web: null,
      );
      final controller = ReceiveController(
        ServerUtils(
          refFunc: () => container,
          getState: () => serverState!,
          getStateOrNull: () => serverState,
          setState: (builder) => serverState = builder(serverState),
        ),
      );

      final longText = '长文本测试' * 2000;
      final wire = ChatWireEnvelope(
        id: 'long-msg-1',
        type: ChatMessageType.text,
        text: longText,
      ).encode();

      await controller.onPrepareUpload(
        HttpServerPrepareUploadEvent(
          sessionId: 'long-text-sess',
          ip: '192.168.10.21',
          info: const rust_server.RegisterDtoV2(
            alias: 'Sender PC',
            version: '2.2',
            deviceModel: 'Windows',
            deviceType: rust_model.DeviceType.desktop,
            fingerprint: 'SENDER_FP',
            port: 53317,
            protocol: rust_model.ProtocolType.https,
            download: false,
          ),
          senderFingerprint: 'SENDER_FP',
          files: {
            'long-msg-1': rust_model.FileDto(
              id: 'long-msg-1',
              fileName: ChatWireEnvelope.wireFileName,
              size: BigInt.from(wire.length * 3),
              fileType: 'text/plain',
              preview: wire,
            ),
          },
        ),
      );

      // Empty fileNameMap instructs Rust to respond with 204 No Content and leave no Active session.
      final decisions = recorder.actions.whereType<IsolateHttpServerPrepareUploadDecisionAction>().toList();
      expect(decisions.single.config?.fileNameMap, isEmpty);
      expect(serverState?.session, isNull);
      final msg = container.read(chatProvider).messagesByPeer['SENDER_FP']!.single;
      expect(msg.type, ChatMessageType.text);
      expect(msg.text, longText);
      expect(msg.status, ChatMessageStatus.sent);
    });

    test('onSessionEnd(cancelled) marks incoming chat file bubble failed and clears server session', () async {
      final container = RefenaContainer(
        overrides: [
          chatProvider.overrideWithNotifier((_) => ChatService(storage: ChatStorage(baseDir: tempDir))),
          settingsProvider.overrideWithNotifier((_) => _TestSettingsService(MockPersistenceService(), tempDir.path)),
          favoritesProvider.overrideWithNotifier((_) => _TestFavoritesService(MockPersistenceService())),
          deviceInfoProvider.overrideWithBuilder(
            (_) => DeviceInfoResult(
              deviceType: DeviceType.desktop,
              deviceModel: 'Windows',
              androidSdkInt: null,
            ),
          ),
          parentIsolateProvider.overrideWithReducer(
            notifier: (_) => IsolateController(initialState: ParentIsolateState.initial(_SyncState())),
            reducer: {
              IsolateHttpServerPrepareUploadDecisionAction: null,
            },
          ),
        ],
      );
      addTearDown(container.disposeContainer);

      final chat = container.notifier(chatProvider);
      await chat.initialize();
      await chat.setPeerTrusted(fingerprint: 'SENDER_FP', trusted: true, alias: 'Sender PC');

      ServerState? serverState = const ServerState(
        alias: 'Receiver PC',
        port: 53317,
        https: true,
        session: null,
        web: null,
      );
      final controller = ReceiveController(
        ServerUtils(
          refFunc: () => container,
          getState: () => serverState!,
          getStateOrNull: () => serverState,
          setState: (builder) => serverState = builder(serverState),
        ),
        chatIdleTimeout: const Duration(seconds: 30),
      );

      await controller.onPrepareUpload(
        HttpServerPrepareUploadEvent(
          sessionId: 'cancel-sess-1',
          ip: '192.168.10.21',
          info: const rust_server.RegisterDtoV2(
            alias: 'Sender PC',
            version: '2.2',
            deviceModel: 'Windows',
            deviceType: rust_model.DeviceType.desktop,
            fingerprint: 'SENDER_FP',
            port: 53317,
            protocol: rust_model.ProtocolType.https,
            download: false,
          ),
          senderFingerprint: 'SENDER_FP',
          files: {
            'file-c': rust_model.FileDto(
              id: 'file-c',
              fileName: 'doc.pdf',
              size: BigInt.from(1024),
              fileType: 'application/pdf',
            ),
          },
        ),
      );

      controller.onSessionEnd(
        HttpServerSessionEndEvent(
          sessionId: 'cancel-sess-1',
          reason: rust_server.SessionEndReasonV2.cancelled,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(serverState?.session, isNull);
      final msg = container.read(chatProvider).messagesByPeer['SENDER_FP']!.single;
      expect(msg.status, ChatMessageStatus.failed);
      expect(msg.errorMessage, '对方已取消发送');
    });
  });
}
