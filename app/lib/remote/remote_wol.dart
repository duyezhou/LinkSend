import 'dart:io';
import 'dart:typed_data';

/// Wake-on-LAN (WoL) IEEE 802.3 magic packet builder & broadcaster.
class WakeOnLanService {
  static Uint8List? parseMacBytes(String? rawMac) {
    if (rawMac == null) {
      return null;
    }
    final hexOnly = rawMac.trim().replaceAll(RegExp(r'[:\-\.]'), '');
    if (hexOnly.length != 12 || !RegExp(r'^[0-9a-fA-F]{12}$').hasMatch(hexOnly)) {
      return null;
    }
    final out = Uint8List(6);
    for (var i = 0; i < 6; i++) {
      out[i] = int.parse(hexOnly.substring(i * 2, i * 2 + 2), radix: 16);
    }
    // Reject all-zero or broadcast MACs
    if (out.every((b) => b == 0) || out.every((b) => b == 0xff)) {
      return null;
    }
    return out;
  }

  static String? normalizeMac(String? rawMac) {
    final bytes = parseMacBytes(rawMac);
    if (bytes == null) {
      return null;
    }
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase()).join(':');
  }

  static Uint8List buildMagicPacket(Uint8List macBytes) {
    if (macBytes.length != 6) {
      throw ArgumentError.value(macBytes.length, 'macBytes', 'Expected 6-byte MAC address');
    }
    final packet = Uint8List(6 + 16 * 6);
    for (var i = 0; i < 6; i++) {
      packet[i] = 0xff;
    }
    for (var copy = 0; copy < 16; copy++) {
      packet.setRange(6 + copy * 6, 6 + (copy + 1) * 6, macBytes);
    }
    return packet;
  }

  /// Sends WoL magic packets to global broadcast and directed subnet broadcast addresses.
  static Future<void> wake({
    required String macAddress,
    String? lastKnownIp,
  }) async {
    final macBytes = parseMacBytes(macAddress);
    if (macBytes == null) {
      throw FormatException('无效的 MAC 地址：$macAddress');
    }
    final packet = buildMagicPacket(macBytes);
    final targets = <InternetAddress>{
      InternetAddress('255.255.255.255'),
    };

    if (lastKnownIp != null) {
      final parsedIp = InternetAddress.tryParse(lastKnownIp.split('%').first);
      if (parsedIp != null && parsedIp.type == InternetAddressType.IPv4) {
        final octets = parsedIp.rawAddress;
        targets.add(InternetAddress('${octets[0]}.${octets[1]}.${octets[2]}.255'));
      }
    }

    try {
      final interfaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          if (!addr.isLoopback) {
            final octets = addr.rawAddress;
            targets.add(InternetAddress('${octets[0]}.${octets[1]}.${octets[2]}.255'));
          }
        }
      }
    } catch (_) {
      // Fallback to 255.255.255.255 if interface enumeration is restricted.
    }

    final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    try {
      socket.broadcastEnabled = true;
      for (final target in targets) {
        socket.send(packet, target, 9);
        socket.send(packet, target, 7);
      }
    } finally {
      socket.close();
    }
  }
}
