import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:localsend_app/desktop/context_menu_batch.dart';
import 'package:logging/logging.dart';
import 'package:win32_registry/win32_registry.dart';

final _logger = Logger('ContextMenuHelper');

/// Restricts peer fingerprints embedded in registry shell commands to a safe
/// whitelist so malformed network peer data cannot inject CLI flags.
String sanitizePeerFingerprintForCommand(String raw) {
  return raw.trim().replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
}

bool _isRunningInTest() {
  return Platform.environment.containsKey('FLUTTER_TEST') ||
      Platform.resolvedExecutable.toLowerCase().contains('flutter_tester');
}

class ContextMenuPeer {
  final String fingerprint;
  final String alias;

  const ContextMenuPeer({
    required this.fingerprint,
    required this.alias,
  });
}

class ContextMenuHelper {
  static const _fileShellSubPath = r'Software\Classes\*\shell\LinkSend';
  static const _dirShellSubPath = r'Software\Classes\Directory\shell\LinkSend';
  static const _menuRootSubPath = r'Software\Classes\LinkSend.ContextMenu';
  static const _subCmdRootSubPath = r'Software\Classes\LinkSend.ContextMenu\shell';

  static List<ContextMenuPeer> _cachedTopPeers = const [];

  static void cacheTopPeers(List<ContextMenuPeer> topPeers) {
    _cachedTopPeers = List<ContextMenuPeer>.unmodifiable(topPeers.take(3));
  }

  static Future<bool> register({
    List<ContextMenuPeer>? topPeers,
  }) async {
    if (!Platform.isWindows || _isRunningInTest()) {
      return false;
    }

    final peers = topPeers ?? _cachedTopPeers;
    if (topPeers != null) {
      cacheTopPeers(topPeers);
    }

    final exe = Platform.resolvedExecutable;
    final hkcu = Registry.currentUser;
    try {
      // 1. Register cascading shell entry for files and directories (HKCU, no UAC)
      for (final rootPath in [_fileShellSubPath, _dirShellSubPath]) {
        final key = hkcu.createKey(rootPath);
        try {
          key.createValue(const RegistryValue.string('MUIVerb', '用 LinkSend 发送'));
          key.createValue(RegistryValue.string('Icon', '"$exe",0'));
          key.createValue(const RegistryValue.string('ExtendedSubCommandsKey', 'LinkSend.ContextMenu'));
        } finally {
          key.close();
        }
      }

      // 2. Rebuild dynamic subcommands for top 3 paired peers + picker + quick share
      _deleteSubKeyIfExists(hkcu, _subCmdRootSubPath);

      var order = 1;
      for (final peer in peers.take(3)) {
        final safeFp = sanitizePeerFingerprintForCommand(peer.fingerprint);
        if (safeFp.isEmpty) continue;
        final shortId = safeFp.length >= 8 ? safeFp.substring(0, 8) : safeFp;
        final subPath = '$_subCmdRootSubPath\\0${order}_peer_$shortId';
        final rawAlias = peer.alias.trim().isEmpty ? '已配对设备' : peer.alias.trim();
        final escapedAlias = rawAlias.replaceAll('&', '&&');
        _writeSubCommand(
          hkcu: hkcu,
          subKeyPath: subPath,
          label: '发送给 $escapedAlias',
          command: '"$exe" --target "$safeFp" --send "%1"',
        );
        order++;
      }

      _writeSubCommand(
        hkcu: hkcu,
        subKeyPath: '$_subCmdRootSubPath\\90_picker',
        label: '选择其他设备...',
        command: '"$exe" --send "%1"',
      );

      _writeSubCommand(
        hkcu: hkcu,
        subKeyPath: '$_subCmdRootSubPath\\99_quickshare',
        label: '生成临时扫码链接',
        command: '"$exe" --target "$kQuickShareTargetToken" --send "%1"',
      );

      // Remove legacy SendTo shortcut if present so Explorer does not show duplicates.
      await _removeLegacySendToShortcut();
      return true;
    } catch (e, st) {
      _logger.severe('Failed to register Windows context menu', e, st);
      return false;
    } finally {
      hkcu.close();
    }
  }

  static Future<bool> unregister() async {
    if (!Platform.isWindows || _isRunningInTest()) {
      return false;
    }
    final hkcu = Registry.currentUser;
    try {
      _deleteSubKeyIfExists(hkcu, _fileShellSubPath);
      _deleteSubKeyIfExists(hkcu, _dirShellSubPath);
      _deleteSubKeyIfExists(hkcu, _menuRootSubPath);
      await _removeLegacySendToShortcut();
      return true;
    } catch (e, st) {
      _logger.warning('Failed to unregister Windows context menu', e, st);
      return false;
    } finally {
      hkcu.close();
    }
  }

  static Future<bool> isRegistered() async {
    if (!Platform.isWindows || _isRunningInTest()) {
      return false;
    }
    try {
      final key = Registry.openPath(
        RegistryHive.currentUser,
        path: _fileShellSubPath,
        desiredAccessRights: AccessRights.readOnly,
      );
      try {
        final subCmd = key.getStringValue('ExtendedSubCommandsKey');
        return subCmd == 'LinkSend.ContextMenu';
      } finally {
        key.close();
      }
    } catch (_) {
      return false;
    }
  }

  static Future<void> syncTopPeersIfEnabled(List<ContextMenuPeer> topPeers) async {
    cacheTopPeers(topPeers);
    if (!Platform.isWindows || _isRunningInTest()) {
      return;
    }
    if (await isRegistered()) {
      await register(topPeers: topPeers);
    }
  }

  static void _writeSubCommand({
    required RegistryKey hkcu,
    required String subKeyPath,
    required String label,
    required String command,
  }) {
    final itemKey = hkcu.createKey(subKeyPath);
    try {
      itemKey.createValue(RegistryValue.string('MUIVerb', label));
    } finally {
      itemKey.close();
    }
    final cmdKey = hkcu.createKey('$subKeyPath\\command');
    try {
      cmdKey.createValue(RegistryValue.string('', command));
    } finally {
      cmdKey.close();
    }
  }

  static void _deleteSubKeyIfExists(RegistryKey hkcu, String subPath) {
    bool exists = false;
    try {
      final probe = Registry.openPath(
        RegistryHive.currentUser,
        path: subPath,
        desiredAccessRights: AccessRights.readOnly,
      );
      probe.close();
      exists = true;
    } catch (_) {
      exists = false;
    }
    if (!exists) return;
    try {
      hkcu.deleteKey(subPath, recursive: true);
    } catch (e) {
      _logger.fine('Ignoring registry delete error for $subPath: $e');
    }
  }

  static Future<void> _removeLegacySendToShortcut() async {
    try {
      final appData = Platform.environment['APPDATA'];
      if (appData == null || appData.isEmpty) return;
      for (final name in const ['LocalSend', 'LinkSend']) {
        final file = File('$appData/Microsoft/Windows/SendTo/$name.lnk');
        if (await file.exists()) {
          await file.delete();
        }
      }
    } catch (_) {}
  }
}

/// Backward-compatible entrypoints used by init.dart, settings_tab_controller.dart,
/// and persistence_provider.dart.
Future<bool> enableContextMenu({List<ContextMenuPeer>? topPeers}) async {
  if (defaultTargetPlatform != TargetPlatform.windows) {
    return false;
  }
  return ContextMenuHelper.register(topPeers: topPeers);
}

Future<bool> disableContextMenu() async {
  if (defaultTargetPlatform != TargetPlatform.windows) {
    return false;
  }
  return ContextMenuHelper.unregister();
}

Future<bool> isContextMenuEnabled() async {
  if (defaultTargetPlatform != TargetPlatform.windows) {
    return false;
  }
  return ContextMenuHelper.isRegistered();
}
