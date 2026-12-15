import 'dart:async';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:localsend_app/model/state/network_state.dart';
import 'package:localsend_app/provider/network/scan_facade.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/remote/remote_provider.dart';
import 'package:localsend_app/util/native/platform_check.dart';
import 'package:localsend_isolates/isolate.dart';
import 'package:localsend_isolates/util/network_interfaces.dart';
import 'package:logging/logging.dart';
import 'package:network_info_plus/network_info_plus.dart' as plugin;
import 'package:refena_flutter/refena_flutter.dart';

final _logger = Logger('NetworkInfo');

final localIpProvider = ReduxProvider<LocalIpService, NetworkState>((ref) {
  return LocalIpService(
    ref,
    ref.notifier(settingsProvider),
  );
});

StreamSubscription? _subscription;
Timer? _pollTimer;

class LocalIpService extends ReduxNotifier<NetworkState> {
  final Ref _ref;
  final SettingsService _settingsService;

  LocalIpService(this._ref, this._settingsService);

  @override
  NetworkState init() {
    return const NetworkState(
      localIps: [],
      initialized: false,
    );
  }

  @override
  get initialAction => InitLocalIpAction();
}

/// Fetches the local IP address and registers listeners + periodic self-healing poll
/// (crucial on Windows when LinkSend starts `--hidden` at boot before Wi-Fi obtains an IP).
class InitLocalIpAction extends ReduxAction<LocalIpService, NetworkState> {
  @override
  NetworkState reduce() {
    if (!kIsWeb) {
      // ignore: discarded_futures
      _subscription?.cancel();
      _pollTimer?.cancel();

      final isTest = Platform.environment.containsKey('FLUTTER_TEST') ||
          Platform.resolvedExecutable.toLowerCase().contains('flutter_tester');

      if (!checkPlatform([TargetPlatform.windows]) && !isTest) {
        _subscription = Connectivity().onConnectivityChanged.listen((_) async {
          await dispatchAsync(FetchLocalIpAction(rebindOnChange: true));
        });
      }

      if (!isTest) {
        _pollTimer = Timer.periodic(const Duration(seconds: 12), (_) {
          dispatchAsync(FetchLocalIpAction(rebindOnChange: true)); // ignore: discarded_futures
        });
      }
    }

    return state;
  }

  @override
  void after() {
    // ignore: discarded_futures
    dispatchAsync(FetchLocalIpAction());
  }
}

class FetchLocalIpAction extends AsyncReduxAction<LocalIpService, NetworkState> {
  final bool rebindOnChange;

  FetchLocalIpAction({this.rebindOnChange = false});

  @override
  Future<NetworkState> reduce() async {
    final prevIps = state.localIps;
    final wasInitialized = state.initialized;
    final nextIps = await _getIp(
      whitelist: notifier._settingsService.state.networkWhitelist,
      blacklist: notifier._settingsService.state.networkBlacklist,
    );

    if (rebindOnChange && wasInitialized && !const ListEquality<String>().equals(prevIps, nextIps)) {
      _logger.info('Local IPs changed ($prevIps -> $nextIps); restarting multicast discovery & refreshing capabilities');
      try {
        notifier._ref.redux(parentIsolateProvider).dispatch(IsolateDiscoveryRestartAction());
      } catch (e) {
        _logger.warning('Failed to restart discovery isolate on IP change', e);
      }
      try {
        unawaited(notifier._ref.notifier(remoteProvider).refreshCapabilities());
      } catch (_) {}
      if (nextIps.isNotEmpty) {
        Future<void>.delayed(const Duration(milliseconds: 700), () {
          try {
            notifier._ref.global.dispatchAsync(StartSmartScan()); // ignore: discarded_futures
          } catch (_) {}
        });
      }
    }

    return NetworkState(
      localIps: nextIps,
      initialized: true,
    );
  }
}

@visibleForTesting
bool shouldQueryWifiIpPlugin({TargetPlatform? platform}) {
  // On Windows 11 (24H2+), network_info_plus.getWifiIP() calls WlanQueryInterface
  // (wlan_intf_opcode_current_connection), which triggers the Windows Location privacy
  // indicator in the taskbar tray on every periodic poll. Dart's NetworkInterface.list()
  // already enumerates all Windows adapters via GetAdaptersAddresses without WLAN/Location APIs.
  final target = platform ?? defaultTargetPlatform;
  return target != TargetPlatform.windows;
}

Future<List<String>> _getIp({
  required List<String>? whitelist,
  required List<String>? blacklist,
}) async {
  String? ip;
  if (shouldQueryWifiIpPlugin()) {
    final info = plugin.NetworkInfo();
    try {
      ip = await info.getWifiIP();
    } catch (e) {
      _logger.warning('Failed to get wifi IP', e);
    }
  }

  final nativeResult =
      (await getNetworkInterfaces(
            whitelist: whitelist,
            blacklist: blacklist,
          ))
          .map((interface) => interface.addresses.map((a) => a.address).toList())
          .expand((ip) => ip)
          .where((ip) => !ip.contains(':')) // ignore IPv6 for now
          .toList();

  final addresses = rankIpAddresses(nativeResult, ip);
  return addresses;
}

List<String> rankIpAddresses(List<String> nativeResult, String? thirdPartyResult) {
  if (thirdPartyResult == null) {
    return nativeResult._rankIpAddresses(null);
  } else if (nativeResult.isEmpty) {
    return [thirdPartyResult];
  } else if (thirdPartyResult.endsWith('.1')) {
    return {thirdPartyResult, ...nativeResult}.toList()._rankIpAddresses(null);
  } else {
    return {thirdPartyResult, ...nativeResult}.toList()._rankIpAddresses(thirdPartyResult);
  }
}

bool _isCgnatOrFakeTunIp(String ip) {
  if (ip.startsWith('198.18.') || ip.startsWith('198.19.') || ip.startsWith('169.254.')) {
    return true;
  }
  final parts = ip.split('.');
  if (parts.length == 4 && parts[0] == '100') {
    final second = int.tryParse(parts[1]) ?? -1;
    if (second >= 64 && second <= 127) {
      return true; // Tailscale / Carrier-Grade NAT (/32 tunnel)
    }
  }
  return false;
}

extension ListIpExt on List<String> {
  List<String> _rankIpAddresses(String? primary) {
    return sorted((a, b) {
      int score(String addr) {
        if (addr == primary && !_isCgnatOrFakeTunIp(addr)) return 20;
        if (_isCgnatOrFakeTunIp(addr)) return -5;
        if (addr.endsWith('.1')) return 0;
        if (addr.startsWith('192.168.') || addr.startsWith('172.') || addr.startsWith('10.')) return 5;
        return 1;
      }

      return score(b).compareTo(score(a));
    });
  }
}
