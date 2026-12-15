import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/chat/chat_provider.dart';
import 'package:localsend_app/chat/chat_storage.dart';
import 'package:localsend_app/model/state/nearby_devices_state.dart';
import 'package:localsend_app/provider/device_info_provider.dart';
import 'package:localsend_app/provider/favorites_provider.dart';
import 'package:localsend_app/provider/http_provider.dart';
import 'package:localsend_app/provider/logging/discovery_logs_provider.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/util/native/android_native_bridge.dart';
import 'package:localsend_isolates/isolate.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/rust/api/cancel.dart';
import 'package:localsend_isolates/rust/api/http.dart';
import 'package:localsend_isolates/rust/api/model.dart' as rust_model;
import 'package:localsend_isolates/rust/frb_generated.dart';
import 'package:refena_flutter/refena_flutter.dart';

class _SyncState extends Fake implements SyncState {}

class _CancelToken extends Fake implements RsCancellationToken {
  @override
  void cancel() {}
}

class _RustApi extends Fake implements RustLibApi {
  @override
  RsCancellationToken crateApiCancelCreateCancellationToken() => _CancelToken();

  @override
  Future<rust_model.FileMetadata?> crateApiMetadataReadFileMetadata({required String path}) async => null;
}

class _MockClient extends Fake implements RsHttpClient {
  Future<PrepareUploadResult> Function()? onPrepareUpload;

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
    return onPrepareUpload != null ? onPrepareUpload!() : const PrepareUploadResult(statusCode: 204, response: null);
  }

  @override
  Future<void> cancel({
    required rust_model.ProtocolType protocol,
    required String ip,
    required int port,
    required String sessionId,
  }) async {}
}

class _MockClientCollection extends Fake implements HttpClientCollection {
  final RsHttpClient client;

  _MockClientCollection(this.client);

  @override
  RsHttpClient pinnedTo(String fingerprint) => client;
}

class _DummyNearbyService extends NearbyDevicesService {
  final Map<String, Device> _devices;

  _DummyNearbyService(this._devices)
      : super(
          isolateController: IsolateController(initialState: ParentIsolateState.initial(_SyncState())),
          favoriteService: _FakeFavoritesService(),
          discoveryLogs: _FakeDiscoveryLogger(),
        );

  @override
  NearbyDevicesState init() => NearbyDevicesState(
    runningFavoriteScan: false,
    runningIps: const {},
    devices: _devices,
    signalingDevices: const {},
  );
}

class _FakeFavoritesService extends Fake implements FavoritesService {}

class _FakeDiscoveryLogger extends Fake implements DiscoveryLogger {}

Device _device(String fp, String alias) {
  return Device(
    signalingId: null,
    ip: '192.168.1.50',
    version: '2.2',
    port: 53317,
    https: true,
    fingerprint: fp,
    alias: alias,
    deviceModel: 'Windows',
    deviceType: DeviceType.desktop,
    download: false,
    channels: const [],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const nativeChannel = MethodChannel('org.localsend.linksend/android_native');
  late Directory tempDir;
  late List<MethodCall> calls;

  setUpAll(() {
    RustLib.initMock(api: _RustApi());
  });

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('linksend_direct_share_test_');
    calls = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      nativeChannel,
      (call) async {
        calls.add(call);
        return null;
      },
    );
  });

  tearDown(() {
    AndroidNativeBridge.instance.debugReset();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      nativeChannel,
      null,
    );
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('Direct Share starts FGS before prepareUpload, surfaces exact failure reason, and always stops FGS', () async {
    final stagedFile = File('${tempDir.path}/photo.jpg')..writeAsBytesSync([1, 2, 3, 4]);
    final client = _MockClient()
      ..onPrepareUpload = () async {
        // Verify foreground service is already ref-counted (> 1: prestarted + beginTransfer) BEFORE prepareUpload completes.
        expect(AndroidNativeBridge.instance.debugActiveTransferCount, greaterThanOrEqualTo(2));
        throw const RsHttpClientError.statusCode(status: 409, message: 'Blocked by another session');
      };

    final target = _device('TARGET_PC', 'Studio PC');
    final container = RefenaContainer(
      overrides: [
        chatProvider.overrideWithNotifier(
          (_) => ChatService(
            storage: ChatStorage(baseDir: tempDir),
            busyRetryDelay: const Duration(milliseconds: 5),
          ),
        ),
        httpProvider.overrideWithBuilder((_) => _MockClientCollection(client)),
        deviceFullInfoProvider.overrideWithBuilder((_) => _device('SELF_PHONE', 'Galaxy S24+')),
        nearbyDevicesProvider.overrideWithNotifier((_) => _DummyNearbyService({'TARGET_PC': target})),
      ],
    );
    addTearDown(container.disposeContainer);

    await container.notifier(chatProvider).initialize();
    await container.notifier(chatProvider).setPeerTrusted(fingerprint: 'TARGET_PC', trusted: true, alias: 'Studio PC');

    AndroidNativeBridge.instance.debugReset(ref: container);
    AndroidNativeBridge.instance.debugOverrideIsAndroid = true;

    await AndroidNativeBridge.instance.debugHandleDirectSharePayload({
      'targetFingerprint': 'TARGET_PC',
      'files': [stagedFile.path],
      'text': '',
      'prestartedFgs': true,
    });

    // FGS ref-count returns cleanly to 0 and stopTransferService is called.
    expect(AndroidNativeBridge.instance.debugActiveTransferCount, 0);
    expect(calls.where((c) => c.method == 'startTransferService'), isNotEmpty);
    expect(calls.where((c) => c.method == 'stopTransferService').length, 1);

    // Exact error message is surfaced in error feedback notification/toast.
    final feedback = calls.where((c) => c.method == 'showQuickSendFeedback').single;
    final args = feedback.arguments as Map;
    expect(args['isError'], isTrue);
    expect(args['message'], contains('对方正忙，请点击重试'));
  });

  test('Direct Share shows success feedback and releases prestarted FGS on success', () async {
    final client = _MockClient()
      ..onPrepareUpload = () async => const PrepareUploadResult(statusCode: 204, response: null);

    final target = _device('TARGET_PC', 'Studio PC');
    final container = RefenaContainer(
      overrides: [
        chatProvider.overrideWithNotifier((_) => ChatService(storage: ChatStorage(baseDir: tempDir))),
        httpProvider.overrideWithBuilder((_) => _MockClientCollection(client)),
        deviceFullInfoProvider.overrideWithBuilder((_) => _device('SELF_PHONE', 'Galaxy S24+')),
        nearbyDevicesProvider.overrideWithNotifier((_) => _DummyNearbyService({'TARGET_PC': target})),
      ],
    );
    addTearDown(container.disposeContainer);

    await container.notifier(chatProvider).initialize();
    await container.notifier(chatProvider).setPeerTrusted(fingerprint: 'TARGET_PC', trusted: true, alias: 'Studio PC');

    AndroidNativeBridge.instance.debugReset(ref: container);
    AndroidNativeBridge.instance.debugOverrideIsAndroid = true;

    await AndroidNativeBridge.instance.debugHandleDirectSharePayload({
      'targetFingerprint': 'TARGET_PC',
      'files': <String>[],
      'text': 'Shared text from Android',
      'prestartedFgs': true,
    });

    expect(AndroidNativeBridge.instance.debugActiveTransferCount, 0);
    expect(calls.where((c) => c.method == 'stopTransferService').length, 1);

    final feedback = calls.where((c) => c.method == 'showQuickSendFeedback').single;
    final args = feedback.arguments as Map;
    expect(args['isError'], isFalse);
    expect(args['message'], '已发送给 Studio PC');
  });
}
