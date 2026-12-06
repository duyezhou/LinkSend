import 'dart:async';

import 'package:localsend_app/chat/chat_provider.dart';
import 'package:localsend_app/provider/favorites_provider.dart';
import 'package:localsend_app/provider/local_ip_provider.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:refena_flutter/refena_flutter.dart';

/// Returns true if [ip] is a standard LAN IPv4 address suitable for `/24` subnet sweeping
/// (excludes Tailscale/CGNAT `100.64.0.0/10`, Clash TUN `198.18.0.0/15`, loopback, and link-local).
bool isBroadcastableLanIpv4(String ip) {
  final parts = ip.split('.');
  if (parts.length != 4) return false;
  final a = int.tryParse(parts[0]) ?? -1;
  final b = int.tryParse(parts[1]) ?? -1;
  if (a == 127 || (a == 169 && b == 254) || (a == 198 && (b == 18 || b == 19))) {
    return false;
  }
  if (a == 100 && b >= 64 && b <= 127) {
    return false; // Tailscale / CGNAT /32 tunnel
  }
  return a == 192 || a == 172 || a == 10;
}

/// Builds Wave-1 `/24` representative IPs (own LAN interfaces + same-`/16` historical peer `/24`s)
/// and optional Wave-2 `/20` neighbor `/24`s for hotel/enterprise Wi-Fi (`172.16-31.x.y`).
({List<String> wave1Subnets, List<String> wave2WideSubnets}) buildSmartSubnetTargets({
  required List<String> localIps,
  required Iterable<String> knownPeerIps,
}) {
  final seenPrefixes = <String>{};
  final wave1 = <String>[];

  void addRepresentative(String ip) {
    if (!isBroadcastableLanIpv4(ip)) return;
    final idx = ip.lastIndexOf('.');
    if (idx <= 0) return;
    final prefix = ip.substring(0, idx + 1); // e.g. "172.16.32."
    if (seenPrefixes.add(prefix)) {
      wave1.add(ip);
    }
  }

  for (final ip in localIps) {
    addRepresentative(ip);
  }

  final localTwoOctetPrefixes = localIps
      .where(isBroadcastableLanIpv4)
      .map((ip) {
        final p = ip.split('.');
        return '${p[0]}.${p[1]}.';
      })
      .toSet();

  for (final peerIp in knownPeerIps) {
    if (localTwoOctetPrefixes.any((pfx) => peerIp.startsWith(pfx))) {
      // Probe the peer's historical /24 right in Wave 1 (e.g. 172.16.33.1 when we moved to 172.16.32.37)
      final parts = peerIp.split('.');
      if (parts.length == 4) {
        addRepresentative('${parts[0]}.${parts[1]}.${parts[2]}.1');
      }
    }
  }

  // Wave 2: On wide enterprise/hotel/router subnets (/20 on 172.16-31.x.y or 10.x.y.z, /22 on 192.168.x.y),
  // prepare sibling /24 blocks so devices assigned different third octets still find each other when paired peers are missing.
  final wave2 = <String>[];
  for (final ip in localIps) {
    final parts = ip.split('.');
    if (parts.length != 4) continue;
    final a = int.tryParse(parts[0]) ?? -1;
    final b = int.tryParse(parts[1]) ?? -1;
    final c = int.tryParse(parts[2]) ?? -1;
    if ((a == 172 && b >= 16 && b <= 31 && c >= 0) || (a == 10 && b >= 0 && c >= 0)) {
      final baseC = c & 0xF0; // /20 block (16 /24s)
      for (var subC = baseC; subC < baseC + 16 && subC <= 255; subC++) {
        final rep = '$a.$b.$subC.1';
        final prefix = '$a.$b.$subC.';
        if (seenPrefixes.add(prefix)) {
          wave2.add(rep);
        }
      }
    } else if (a == 192 && b == 168 && c >= 0) {
      final baseC = c & 0xFC; // /22 supernet (4 /24s, e.g. 192.168.0..3.x)
      for (var subC = baseC; subC < baseC + 4 && subC <= 255; subC++) {
        final rep = '$a.$b.$subC.1';
        final prefix = '$a.$b.$subC.';
        if (seenPrefixes.add(prefix)) {
          wave2.add(rep);
        }
      }
    }
  }

  return (wave1Subnets: wave1, wave2WideSubnets: wave2);
}

/// Discovers devices in stages:
/// 1. Refreshes local IPs so boot-time / network-switch stale IPs are never used.
/// 2. Sends UDP multicast announcements AND directly HTTP-probes all favorites + saved `chatProvider.peers` `lastIp`s.
/// 3. Runs Wave-1 HTTP `/24` scan on active LAN interfaces + historical peer `/24`s.
/// 4. If paired peers are still offline on a `172.16-31.x.y` `/20` wide Wi-Fi, sweeps sibling `/24` blocks in batches of 4,
///    stopping early as soon as paired peers come online.
class StartSmartScan extends AsyncGlobalAction {
  static const maxInterfaces = 8;

  @override
  Future<void> reduce() async {
    try {
      await ref.redux(localIpProvider).dispatchAsync(FetchLocalIpAction(rebindOnChange: true));
    } catch (_) {}

    final favorites = ref.read(favoritesProvider);
    final settings = ref.read(settingsProvider);
    final chatPeers = ref.read(chatProvider).peers;
    final allLocalIps = ref.read(localIpProvider).localIps.take(maxInterfaces).toList();

    final knownPeerTargets = <(String, int)>[];
    final knownPeerIps = <String>[];
    for (final peer in chatPeers.values) {
      final ip = peer.lastIp?.trim();
      if (ip != null && ip.isNotEmpty && !ip.contains(':')) {
        knownPeerIps.add(ip);
        knownPeerTargets.add((ip, peer.lastPort ?? settings.port));
      }
    }

    final (:wave1Subnets, :wave2WideSubnets) = buildSmartSubnetTargets(
      localIps: allLocalIps,
      knownPeerIps: knownPeerIps,
    );

    await ref
        .redux(nearbyDevicesProvider)
        .dispatchAsync(
          StartStagedScan(
            favorites: favorites,
            extraTargets: knownPeerTargets,
            interfaces: wave1Subnets,
            port: settings.port,
            https: settings.https,
            grace: const Duration(milliseconds: 700),
          ),
        );

    // Always run Wave-1 HTTP subnet scan on multi-NIC / hotspot / 10.x / 172.x networks or when any paired peer is still offline
    final onlineFps = ref.read(nearbyDevicesProvider).devices.keys.map((k) => k.toUpperCase()).toSet();
    final trustedPeers = chatPeers.values.where((p) => p.trusted).toList();
    final hasOfflineTrustedPeer = trustedPeers.any((p) => !onlineFps.contains(p.fingerprint.toUpperCase()));

    if (wave1Subnets.isNotEmpty &&
        (hasOfflineTrustedPeer ||
            onlineFps.isEmpty ||
            allLocalIps.length > 1 ||
            wave1Subnets.any(
              (ip) =>
                  ip.startsWith('10.') ||
                  ip.startsWith('172.') ||
                  ip.startsWith('192.168.43.') ||
                  ip.startsWith('192.168.137.'),
            ))) {
      await ref.global.dispatchAsync(StartLegacySubnetScan(subnets: wave1Subnets));
    }

    // Wave-2: Wide /20 enterprise/hotel Wi-Fi expansion when paired peers moved to a different /24 block
    if (wave2WideSubnets.isNotEmpty) {
      bool stillMissingPeer() {
        final nowOnline = ref.read(nearbyDevicesProvider).devices.keys.map((k) => k.toUpperCase()).toSet();
        if (trustedPeers.isNotEmpty) {
          return trustedPeers.any((p) => !nowOnline.contains(p.fingerprint.toUpperCase()));
        }
        return nowOnline.isEmpty;
      }

      for (var i = 0; i < wave2WideSubnets.length && stillMissingPeer(); i += 4) {
        final batch = wave2WideSubnets.skip(i).take(4).toList();
        await ref.global.dispatchAsync(StartLegacySubnetScan(subnets: batch));
      }
    }
  }
}

/// HTTP based discovery on a fixed set of subnets.
class StartLegacySubnetScan extends AsyncGlobalAction {
  final List<String> subnets;

  StartLegacySubnetScan({
    required this.subnets,
  });

  @override
  Future<void> reduce() async {
    final settings = ref.read(settingsProvider);
    final port = settings.port;
    final https = settings.https;

    // send announcement in parallel
    ref.redux(nearbyDevicesProvider).dispatch(StartMulticastScan());

    await Future.wait<void>([
      for (final subnet in subnets) ref.redux(nearbyDevicesProvider).dispatchAsync(StartLegacyScan(port: port, localIp: subnet, https: https)),
    ]);
  }
}
