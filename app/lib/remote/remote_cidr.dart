import 'dart:io';
import 'dart:typed_data';

/// SubnetDesk-compatible CIDR source network allowlist validator.
/// Empty configuration defaults to private LAN + Tailscale/WireGuard/VPN ranges.
class RemoteCidrAllowlist {
  static const List<String> defaultCidrs = [
    '127.0.0.0/8',
    '10.0.0.0/8',
    '172.16.0.0/12',
    '192.168.0.0/16',
    '100.64.0.0/10', // Tailscale / CGNAT VPN
    '169.254.0.0/16', // Link-local
    '::1/128',
    'fc00::/7', // Unique Local IPv6 (WireGuard / LAN)
    'fe80::/10', // Link-local IPv6
  ];

  final List<_ParsedCidr> _rules;

  RemoteCidrAllowlist._(this._rules);

  factory RemoteCidrAllowlist.parse(String rawConfig) {
    final tokens = rawConfig
        .split(RegExp(r'[\s,;]+'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();

    final sourceList = tokens.isEmpty ? defaultCidrs : tokens;
    final parsed = <_ParsedCidr>[];
    for (final item in sourceList) {
      final rule = _ParsedCidr.tryParse(item);
      if (rule != null) {
        parsed.add(rule);
      }
    }
    return RemoteCidrAllowlist._(parsed);
  }

  /// Validates that [rawConfig] contains only valid CIDR or IP entries (or is empty).
  static String? validateConfig(String rawConfig) {
    final tokens = rawConfig
        .split(RegExp(r'[\s,;]+'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty);
    for (final token in tokens) {
      if (_ParsedCidr.tryParse(token) == null) {
        return '无效的网段或 IP 格式：$token';
      }
    }
    return null;
  }

  bool isAllowed(InternetAddress source) {
    final normalized = _normalizeAddress(source);
    if (normalized.isLoopback) {
      return true;
    }
    for (final rule in _rules) {
      if (rule.matches(normalized)) {
        return true;
      }
    }
    return false;
  }

  static InternetAddress _normalizeAddress(InternetAddress addr) {
    final raw = addr.rawAddress;
    // Unwrap IPv4-mapped IPv6 addresses (::ffff:a.b.c.d)
    if (raw.length == 16) {
      bool isMapped = true;
      for (var i = 0; i < 10; i++) {
        if (raw[i] != 0) {
          isMapped = false;
          break;
        }
      }
      if (isMapped && raw[10] == 0xff && raw[11] == 0xff) {
        return InternetAddress.fromRawAddress(Uint8List.sublistView(raw, 12, 16));
      }
    }
    // Strip IPv6 scope zone if needed by recreating from raw bytes
    if (raw.length == 16 && addr.address.contains('%')) {
      return InternetAddress.fromRawAddress(raw);
    }
    return addr;
  }
}

class _ParsedCidr {
  final Uint8List networkBytes;
  final int prefixLength;

  const _ParsedCidr(this.networkBytes, this.prefixLength);

  static _ParsedCidr? tryParse(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    final parts = trimmed.split('/');
    if (parts.length > 2) {
      return null;
    }
    final hostPart = parts[0].split('%').first;
    final addr = InternetAddress.tryParse(hostPart);
    if (addr == null) {
      return null;
    }
    final maxBits = addr.rawAddress.length * 8;
    final int prefix;
    if (parts.length == 1) {
      prefix = maxBits;
    } else {
      final parsedPrefix = int.tryParse(parts[1]);
      if (parsedPrefix == null || parsedPrefix < 0 || parsedPrefix > maxBits) {
        return null;
      }
      prefix = parsedPrefix;
    }
    return _ParsedCidr(addr.rawAddress, prefix);
  }

  bool matches(InternetAddress candidate) {
    final raw = candidate.rawAddress;
    if (raw.length != networkBytes.length) {
      return false;
    }
    final fullBytes = prefixLength ~/ 8;
    final remBits = prefixLength % 8;
    for (var i = 0; i < fullBytes; i++) {
      if (raw[i] != networkBytes[i]) {
        return false;
      }
    }
    if (remBits > 0) {
      final mask = (0xff << (8 - remBits)) & 0xff;
      if ((raw[fullBytes] & mask) != (networkBytes[fullBytes] & mask)) {
        return false;
      }
    }
    return true;
  }
}
