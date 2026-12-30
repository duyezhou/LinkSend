import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/chat/chat_models.dart';
import 'package:localsend_app/remote/remote_cidr.dart';
import 'package:localsend_app/remote/remote_client.dart';
import 'package:localsend_app/remote/remote_models.dart';
import 'package:localsend_app/remote/remote_wol.dart';

void main() {
  group('RemoteCidrAllowlist', () {
    test('default policy allows LAN and Tailscale/VPN ranges and rejects public IPs', () {
      final allowlist = RemoteCidrAllowlist.parse('');
      expect(allowlist.isAllowed(InternetAddress('192.168.1.25')), isTrue);
      expect(allowlist.isAllowed(InternetAddress('10.0.4.12')), isTrue);
      expect(allowlist.isAllowed(InternetAddress('100.88.12.3')), isTrue);
      expect(allowlist.isAllowed(InternetAddress('::ffff:192.168.1.25')), isTrue);
      expect(allowlist.isAllowed(InternetAddress('8.8.8.8')), isFalse);
      expect(allowlist.isAllowed(InternetAddress('1.1.1.1')), isFalse);
    });

    test('custom CIDR list enforces exact subnet boundaries', () {
      expect(RemoteCidrAllowlist.validateConfig('192.168.50.0/24, 10.10.0.1'), isNull);
      expect(RemoteCidrAllowlist.validateConfig('999.999.1.1/99'), isNotNull);

      final custom = RemoteCidrAllowlist.parse('192.168.50.0/24');
      expect(custom.isAllowed(InternetAddress('192.168.50.99')), isTrue);
      expect(custom.isAllowed(InternetAddress('192.168.51.1')), isFalse);
    });
  });

  group('WakeOnLanService', () {
    test('normalizes MAC and builds valid 102-byte IEEE 802.3 magic packet', () {
      final norm = WakeOnLanService.normalizeMac('a0-b1-c2-d3-e4-f5');
      expect(norm, 'A0:B1:C2:D3:E4:F5');

      final macBytes = WakeOnLanService.parseMacBytes(norm)!;
      final packet = WakeOnLanService.buildMagicPacket(macBytes);
      expect(packet.length, 102);
      expect(packet.sublist(0, 6), everyElement(0xFF));
      expect(packet.sublist(6, 12), [0xA0, 0xB1, 0xC2, 0xD3, 0xE4, 0xF5]);
      expect(packet.sublist(96, 102), [0xA0, 0xB1, 0xC2, 0xD3, 0xE4, 0xF5]);
    });
  });

  group('Endpoint parsing, HMAC auth, and bidirectional pairing serialization', () {
    test('parses IPv4, IPv6, and hostnames with or without explicit port', () {
      expect(parseRemoteEndpoint('192.168.1.20'), (host: '192.168.1.20', port: 53318));
      expect(parseRemoteEndpoint('192.168.1.20:22000'), (host: '192.168.1.20', port: 22000));
      expect(parseRemoteEndpoint('[fd00::20]:53318'), (host: 'fd00::20', port: 53318));
      expect(parseRemoteEndpoint('fd00::20'), (host: 'fd00::20', port: 53318));
    });

    test('verifies salted password hash and HMAC signature', () {
      final hashed = RemoteHostSettings.hashPassword('secret-pass-123');
      final settings = RemoteHostSettings(passwordHash: hashed.hash, passwordSalt: hashed.salt);
      expect(settings.verifyPassword('secret-pass-123'), isTrue);
      expect(settings.verifyPassword('wrong-pass'), isFalse);

      final token = generatePairToken();
      expect(token.length, 64);
      final sig1 = computeRemoteAuthHmac(
        pairToken: token,
        clientFingerprint: 'AAAA',
        serverFingerprint: 'BBBB',
        timestampSec: 1700000000,
        path: '/api/unidesk/v1/ws',
      );
      final sig2 = computeRemoteAuthHmac(
        pairToken: token,
        clientFingerprint: 'AAAA',
        serverFingerprint: 'BBBB',
        timestampSec: 1700000000,
        path: '/api/unidesk/v1/ws',
      );
      expect(constantTimeEquals(sig1, sig2), isTrue);
    });

    test('ChatPeer round-trips pairing token, MAC, favorite, and group metadata', () {
      final peer = ChatPeer(
        fingerprint: 'abcdef123456',
        alias: 'Office-PC',
        pairToken: '0123456789abcdef0123456789abcdef',
        remotePort: 53318,
        macAddress: 'AA:BB:CC:DD:EE:FF',
        favorite: true,
        groupName: '办公室',
        trusted: true,
      );
      final restored = ChatPeer.fromJson(peer.toJson());
      expect(restored.fingerprint, 'ABCDEF123456');
      expect(restored.pairToken, peer.pairToken);
      expect(restored.macAddress, 'AA:BB:CC:DD:EE:FF');
      expect(restored.favorite, isTrue);
      expect(restored.groupName, '办公室');
      expect(restored.trusted, isTrue);
    });
  });

  group('RemoteQualityPreset and zoom boost', () {
    test('original preset preserves native resolution and is default fallback', () {
      expect(RemoteQualityPreset.original.label, '原画');
      expect(RemoteQualityPreset.original.maxWidth, 0);
      expect(RemoteQualityPreset.original.jpegQuality, 90);
      expect(RemoteQualityPreset.fromName('original'), RemoteQualityPreset.original);
      expect(RemoteQualityPreset.fromName('unknown_value'), RemoteQualityPreset.original);
      expect(RemoteQualityPreset.fromName(null), RemoteQualityPreset.original);
    });

    test('RemoteClientSession defaults to original and manages zoom boost without losing selection', () {
      final session = RemoteClientSession(
        sessionId: 's1',
        peerFingerprint: 'PEERFP',
        peerAlias: 'Office-PC',
        host: '192.168.1.20',
        port: 53318,
        myFingerprint: 'MYFP',
      );
      addTearDown(session.dispose);

      expect(session.quality, RemoteQualityPreset.original);
      expect(session.effectiveQuality, RemoteQualityPreset.original);
      expect(session.isZoomBoostActive, isFalse);

      session.setQuality(RemoteQualityPreset.balanced);
      expect(session.quality, RemoteQualityPreset.balanced);
      expect(session.effectiveQuality, RemoteQualityPreset.balanced);

      session.setZoomBoost(true);
      expect(session.isZoomBoostActive, isTrue);
      expect(session.quality, RemoteQualityPreset.balanced);
      expect(session.effectiveQuality, RemoteQualityPreset.original);

      session.setZoomBoost(false);
      expect(session.isZoomBoostActive, isFalse);
      expect(session.effectiveQuality, RemoteQualityPreset.balanced);

      session.setZoomBoost(true);
      session.setQuality(RemoteQualityPreset.smooth);
      expect(session.isZoomBoostActive, isFalse);
      expect(session.quality, RemoteQualityPreset.smooth);
      expect(session.effectiveQuality, RemoteQualityPreset.smooth);
    });
  });
}
