import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:localsend_app/chat/chat_conversation_view.dart';
import 'package:localsend_app/chat/chat_models.dart';
import 'package:localsend_app/chat/chat_provider.dart';
import 'package:localsend_app/gen/assets.gen.dart';
import 'package:localsend_app/pages/home_page.dart';
import 'package:localsend_app/provider/animation_provider.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/provider/network/scan_facade.dart';
import 'package:localsend_app/quick_share/quick_share_dialog.dart';
import 'package:localsend_app/remote/remote_provider.dart';
import 'package:localsend_app/remote/widgets/manual_connect_dialog.dart';
import 'package:localsend_app/remote/widgets/remote_session_page.dart';
import 'package:localsend_app/util/ui/snackbar.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:refena_flutter/refena_flutter.dart';

class ChatTab extends StatefulWidget {
  const ChatTab({super.key});

  @override
  State<ChatTab> createState() => _ChatTabState();
}

class _ChatTabState extends State<ChatTab> with Refena {
  String _selectedGroupFilter = '__ALL__';
  bool _sidebarExpanded = false;
  Timer? _presenceHeartbeatTimer;

  @override
  void initState() {
    super.initState();
    ensureRef((ref) async {
      await ref.notifier(chatProvider).initialize();
      try {
        await ref.global.dispatchAsync(StartSmartScan());
      } catch (_) {}

      final isTest = Platform.environment.containsKey('FLUTTER_TEST') ||
          Platform.resolvedExecutable.toLowerCase().contains('flutter_tester');
      if (!isTest && mounted) {
        _presenceHeartbeatTimer = Timer.periodic(const Duration(seconds: 25), (_) {
          if (!mounted) return;
          try {
            if (ref.read(sleepProvider)) return;
            final peers = ref.read(chatProvider).peers;
            final online = ref.read(nearbyDevicesProvider).devices;
            final hasOfflinePaired = peers.values.any((p) => p.trusted && !online.containsKey(p.fingerprint));
            if (online.isEmpty || hasOfflinePaired) {
              ref.global.dispatchAsync(StartSmartScan()); // ignore: discarded_futures
            } else {
              ref.redux(nearbyDevicesProvider).dispatch(StartMulticastScan());
            }
          } catch (_) {}
        });
      }
    });
  }

  @override
  void dispose() {
    _presenceHeartbeatTimer?.cancel();
    super.dispose();
  }

  Future<void> _showPeerContextMenu(BuildContext context, _PeerListItem item, {Offset? globalPos}) async {
    final theme = Theme.of(context);
    final isFav = item.peer?.favorite == true;
    String? action;

    if (globalPos != null) {
      final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
      if (overlay != null) {
        action = await showMenu<String>(
          context: context,
          position: RelativeRect.fromRect(
            Rect.fromLTWH(globalPos.dx, globalPos.dy, 1, 1),
            Offset.zero & overlay.size,
          ),
          items: [
            PopupMenuItem(
              value: 'fav',
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(isFav ? Icons.star_outline_rounded : Icons.star_rounded, size: 19, color: Colors.amber.shade700),
                title: Text(isFav ? '取消星标收藏' : '设为星标收藏'),
              ),
            ),
            const PopupMenuDivider(),
            PopupMenuItem(
              value: 'delete',
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.delete_outline_rounded, size: 19, color: theme.colorScheme.error),
                title: Text('删除联系人', style: TextStyle(color: theme.colorScheme.error)),
              ),
            ),
          ],
        );
      }
    } else {
      action = await showModalBottomSheet<String>(
        context: context,
        useSafeArea: true,
        builder: (sheetCtx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
                child: Row(
                  children: [
                    const Icon(Icons.devices_rounded, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        item.alias,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: Icon(isFav ? Icons.star_outline_rounded : Icons.star_rounded, color: Colors.amber.shade700),
                title: Text(isFav ? '取消星标收藏' : '设为星标收藏'),
                onTap: () => Navigator.pop(sheetCtx, 'fav'),
              ),
              ListTile(
                leading: Icon(Icons.delete_outline_rounded, color: theme.colorScheme.error),
                title: Text('删除该联系人及聊天记录', style: TextStyle(color: theme.colorScheme.error)),
                onTap: () => Navigator.pop(sheetCtx, 'delete'),
              ),
              const SizedBox(height: 6),
            ],
          ),
        ),
      );
    }

    if (action == null || !context.mounted) return;
    if (action == 'fav') {
      await ref.notifier(chatProvider).updatePeerOrganization(
            fingerprint: item.fingerprint,
            alias: item.alias,
            favorite: !isFav,
          );
    } else if (action == 'delete') {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dlgCtx) => AlertDialog(
          title: const Text('删除联系人'),
          content: Text('确定删除「${item.alias}」及其全部本地聊天记录吗？'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dlgCtx, false), child: const Text('取消')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: theme.colorScheme.error),
              onPressed: () => Navigator.pop(dlgCtx, true),
              child: const Text('删除'),
            ),
          ],
        ),
      );
      if (confirmed == true && context.mounted) {
        await ref.notifier(chatProvider).deletePeer(
              item.fingerprint,
              onlineIp: item.onlineDevice?.ip,
            );
        if (context.mounted) {
          context.showSnackBar('已删除联系人「${item.alias}」');
        }
      }
    }
  }

  List<String> _collectGroupNames(ChatState chatState) {
    final groups = <String>{};
    for (final p in chatState.peers.values) {
      if (p.groupName != null && p.groupName!.trim().isNotEmpty) {
        groups.add(p.groupName!.trim());
      }
    }
    final sorted = groups.toList()..sort();
    return sorted;
  }

  List<_PeerListItem> _buildPeerList(ChatState chatState, Map<String, Device> onlineDevices) {
    final allFingerprints = <String>{
      ...onlineDevices.keys.map((k) => k.toUpperCase()),
      ...chatState.peers.keys.map((k) => k.toUpperCase()),
    };

    final onlineUpper = <String, Device>{
      for (final e in onlineDevices.entries) e.key.toUpperCase(): e.value,
    };

    final items = <_PeerListItem>[];
    for (final fp in allFingerprints) {
      if (fp.isEmpty) {
        continue;
      }
      final online = onlineUpper[fp];
      final stored = chatState.peers[fp];
      if (_selectedGroupFilter == '__FAV__' && stored?.favorite != true) {
        continue;
      }
      if (_selectedGroupFilter != '__ALL__' && _selectedGroupFilter != '__FAV__' && stored?.groupName != _selectedGroupFilter) {
        continue;
      }
      items.add(
        _PeerListItem(
          fingerprint: fp,
          alias: online?.alias ?? stored?.alias ?? '未知设备',
          deviceModel: online?.deviceModel ?? stored?.deviceModel,
          onlineDevice: online,
          peer: stored,
        ),
      );
    }

    items.sort((a, b) {
      final favCmp = ((b.peer?.favorite ?? false) ? 1 : 0).compareTo((a.peer?.favorite ?? false) ? 1 : 0);
      if (favCmp != 0) {
        return favCmp;
      }
      final onlineCmp = (b.onlineDevice != null ? 1 : 0).compareTo(a.onlineDevice != null ? 1 : 0);
      if (onlineCmp != 0) {
        return onlineCmp;
      }
      final aTime = a.peer?.lastMessageAt?.millisecondsSinceEpoch ?? 0;
      final bTime = b.peer?.lastMessageAt?.millisecondsSinceEpoch ?? 0;
      if (aTime != bTime) {
        return bTime.compareTo(aTime);
      }
      return a.alias.toLowerCase().compareTo(b.alias.toLowerCase());
    });

    return items;
  }

  Future<void> _openSettings(BuildContext context) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
    );
  }

  Future<void> _openManualConnect(BuildContext context, bool isSplit) async {
    final addedFp = await showDialog<String>(
      context: context,
      builder: (_) => const ManualConnectDialog(),
    );
    if (addedFp != null && context.mounted) {
      if (isSplit) {
        setState(() => _sidebarExpanded = false);
      } else {
        await Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => ChatConversationPage(peerFingerprint: addedFp)),
        );
      }
    }
  }

  Future<void> _onTapPeer(BuildContext context, _PeerListItem item, bool isSplit) async {
    await ref.notifier(chatProvider).selectPeer(item.fingerprint, onlineDevice: item.onlineDevice);
    final share = ref.read(chatProvider).pendingSharePayload;
    if (share != null && item.onlineDevice != null) {
      ref.notifier(chatProvider).setPendingSharePayload(null);
      await ref.notifier(chatProvider).sendDroppedPayload(target: item.onlineDevice!, payload: share);
    }
    if (isSplit) {
      if (_sidebarExpanded) {
        setState(() => _sidebarExpanded = false);
      }
    } else if (context.mounted) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ChatConversationPage(peerFingerprint: item.fingerprint),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final chatState = context.watch(chatProvider);
    final nearbyState = context.watch(nearbyDevicesProvider);
    final remoteSessions = context.watch(remoteProvider.select((s) => s.sessions));
    final items = _buildPeerList(chatState, nearbyState.devices);
    final groups = _collectGroupNames(chatState);

    return LayoutBuilder(
      builder: (context, constraints) {
        final isSplit = constraints.maxWidth >= 600;
        if (!isSplit) {
          return _buildPeerListPane(context, chatState, remoteSessions, items, groups, false);
        }

        final selectedFp = chatState.selectedPeerFingerprint;
        final pendingShare = chatState.pendingSharePayload;
        // Auto-collapse into a 60px icon strip once a chat is open, unless expanded or sharing files.
        final showCollapsedRail = selectedFp != null && !_sidebarExpanded && pendingShare == null;
        final expandedSidebarWidth = constraints.maxWidth >= 840 ? 264.0 : 232.0;

        return Row(
          children: [
            SizedBox(
              width: showCollapsedRail ? 60 : expandedSidebarWidth,
              child: showCollapsedRail
                  ? _buildCollapsedPeerRail(context, remoteSessions, items, selectedFp)
                  : _buildPeerListPane(context, chatState, remoteSessions, items, groups, true),
            ),
            const VerticalDivider(width: 1),
            Expanded(
              child: selectedFp != null
                  ? ChatConversationView(
                      key: ValueKey(selectedFp),
                      peerFingerprint: selectedFp,
                    )
                  : _buildEmptyRightPane(context),
            ),
          ],
        );
      },
    );
  }

  Widget _buildCollapsedPeerRail(
    BuildContext context,
    Map<String, dynamic> remoteSessions,
    List<_PeerListItem> items,
    String selectedFp,
  ) {
    final theme = Theme.of(context);
    final otherUnread = items
        .where((e) => e.fingerprint != selectedFp)
        .fold<int>(0, (sum, e) => sum + (e.peer?.unreadCount ?? 0));

    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      child: Column(
        children: [
          const SizedBox(height: 8),
          IconButton(
            tooltip: '展开对话列表',
            icon: otherUnread > 0
                ? Badge.count(count: otherUnread, child: const Icon(Icons.view_sidebar_outlined))
                : const Icon(Icons.view_sidebar_outlined),
            onPressed: () => setState(() => _sidebarExpanded = true),
          ),
          const Divider(height: 12, indent: 10, endIndent: 10),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(vertical: 4),
              itemCount: items.length,
              itemBuilder: (context, index) {
                final item = items[index];
                final isSelected = item.fingerprint == selectedFp;
                final unread = item.peer?.unreadCount ?? 0;
                final isOnline = item.onlineDevice != null;
                final rune = item.alias.trim().isNotEmpty ? String.fromCharCode(item.alias.trim().runes.first) : '?';

                Widget avatar = Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: isSelected
                        ? theme.colorScheme.primary
                        : (isOnline ? theme.colorScheme.primaryContainer : theme.colorScheme.surfaceContainerHighest),
                    border: isSelected
                        ? Border.all(color: theme.colorScheme.primary, width: 2)
                        : null,
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    rune,
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 15,
                      color: isSelected
                          ? theme.colorScheme.onPrimary
                          : (isOnline ? theme.colorScheme.onPrimaryContainer : theme.colorScheme.onSurfaceVariant),
                    ),
                  ),
                );

                avatar = Stack(
                  clipBehavior: Clip.none,
                  children: [
                    avatar,
                    Positioned(
                      right: -1,
                      bottom: -1,
                      child: Container(
                        width: 11,
                        height: 11,
                        decoration: BoxDecoration(
                          color: isOnline ? Colors.green : Colors.grey,
                          shape: BoxShape.circle,
                          border: Border.all(color: theme.colorScheme.surface, width: 2),
                        ),
                      ),
                    ),
                    if (unread > 0)
                      Positioned(
                        right: -4,
                        top: -4,
                        child: Badge.count(count: unread),
                      ),
                  ],
                );

                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Center(
                    child: Tooltip(
                      message: '${item.alias}${item.onlineDevice?.ip != null ? ' (${item.onlineDevice!.ip})' : ''}',
                      child: GestureDetector(
                        onSecondaryTapUp: (d) => _showPeerContextMenu(context, item, globalPos: d.globalPosition),
                        onLongPressStart: (d) => _showPeerContextMenu(context, item, globalPos: d.globalPosition),
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: () => _onTapPeer(context, item, true),
                          child: avatar,
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          const Divider(height: 12, indent: 10, endIndent: 10),
          if (remoteSessions.isNotEmpty)
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: '返回活跃远控会话 (${remoteSessions.length})',
              icon: Badge.count(
                count: remoteSessions.length,
                child: const Icon(Icons.desktop_windows_rounded, size: 20),
              ),
              onPressed: () {
                final activeId = ref.read(remoteProvider).activeSessionId ?? remoteSessions.keys.last;
                unawaited(
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(builder: (_) => RemoteSessionPage(initialSessionId: activeId)),
                  ),
                );
              },
            ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: '局域网临时扫码快传',
            icon: const Icon(Icons.qr_code_2_rounded, size: 20),
            onPressed: () => QuickShareDialog.open(context),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: '手动输入 IP / 主机名连接',
            icon: const Icon(Icons.add_link_rounded, size: 20),
            onPressed: () => _openManualConnect(context, true),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: '设置',
            icon: const Icon(Icons.settings_outlined, size: 20),
            onPressed: () => _openSettings(context),
          ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }

  Widget _buildPeerListPane(
    BuildContext context,
    ChatState chatState,
    Map<String, dynamic> remoteSessions,
    List<_PeerListItem> items,
    List<String> groups,
    bool isSplit,
  ) {
    final theme = Theme.of(context);
    final selectedFp = chatState.selectedPeerFingerprint;
    final pendingShare = chatState.pendingSharePayload;
    final hasAnyFav = chatState.peers.values.any((p) => p.favorite);

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 4, 6),
          child: Row(
            children: [
              Assets.img.logo128.image(width: 24, height: 24),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'LinkSend',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
                ),
              ),
              if (remoteSessions.isNotEmpty)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: '返回活跃远控会话 (${remoteSessions.length})',
                  icon: Badge.count(
                    count: remoteSessions.length,
                    child: const Icon(Icons.desktop_windows_rounded, size: 20),
                  ),
                  onPressed: () {
                    final activeId = ref.read(remoteProvider).activeSessionId ?? remoteSessions.keys.last;
                    unawaited(
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(builder: (_) => RemoteSessionPage(initialSessionId: activeId)),
                      ),
                    );
                  },
                ),
              IconButton(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.all(6),
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                tooltip: '局域网临时扫码快传（免装 App）',
                icon: const Icon(Icons.qr_code_2_rounded, size: 19),
                onPressed: () => QuickShareDialog.open(context),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.all(6),
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                tooltip: '手动输入 IP / 主机名连接（支持跨网段与 VPN）',
                icon: const Icon(Icons.add_link_rounded, size: 19),
                onPressed: () => _openManualConnect(context, isSplit),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.all(6),
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                tooltip: '扫描局域网设备',
                icon: const Icon(Icons.refresh_rounded, size: 19),
                onPressed: () {
                  ref.global.dispatchAsync(StartSmartScan()); // ignore: discarded_futures
                },
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.all(6),
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                tooltip: '设置',
                icon: const Icon(Icons.settings_outlined, size: 19),
                onPressed: () => _openSettings(context),
              ),
              if (isSplit && selectedFp != null)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.all(6),
                  constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                  tooltip: '收起对话列表',
                  icon: const Icon(Icons.chevron_left_rounded, size: 21),
                  onPressed: () => setState(() => _sidebarExpanded = false),
                ),
            ],
          ),
        ),
        if (hasAnyFav || groups.isNotEmpty)
          SizedBox(
            height: 38,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
              children: [
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    visualDensity: VisualDensity.compact,
                    label: const Text('全部'),
                    selected: _selectedGroupFilter == '__ALL__',
                    onSelected: (_) => setState(() => _selectedGroupFilter = '__ALL__'),
                  ),
                ),
                if (hasAnyFav)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      visualDensity: VisualDensity.compact,
                      label: const Text('收藏'),
                      selected: _selectedGroupFilter == '__FAV__',
                      onSelected: (_) => setState(() => _selectedGroupFilter = '__FAV__'),
                    ),
                  ),
                for (final g in groups)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      visualDensity: VisualDensity.compact,
                      label: Text(g),
                      selected: _selectedGroupFilter == g,
                      onSelected: (_) => setState(() => _selectedGroupFilter = g),
                    ),
                  ),
              ],
            ),
          ),
        if (pendingShare != null)
          Material(
            color: theme.colorScheme.tertiaryContainer,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  Icon(Icons.share_rounded, size: 18, color: theme.colorScheme.onTertiaryContainer),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '点击下方在线设备，立即发送分享内容',
                      style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onTertiaryContainer),
                    ),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.close, size: 18, color: theme.colorScheme.onTertiaryContainer),
                    onPressed: () => ref.notifier(chatProvider).setPendingSharePayload(null),
                  ),
                ],
              ),
            ),
          ),
        const Divider(height: 1),
        Expanded(
          child: items.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.wifi_tethering_rounded, size: 44, color: theme.colorScheme.outline),
                        const SizedBox(height: 12),
                        const Text('正在搜索局域网设备...'),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          alignment: WrapAlignment.center,
                          children: [
                            FilledButton.tonalIcon(
                              onPressed: () => ref.global.dispatchAsync(StartSmartScan()),
                              icon: const Icon(Icons.search, size: 18),
                              label: const Text('扫描'),
                            ),
                            OutlinedButton.icon(
                              onPressed: () => _openManualConnect(context, isSplit),
                              icon: const Icon(Icons.add_link_rounded, size: 18),
                              label: const Text('IP 直连'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                )
              : ListView.builder(
                  itemCount: items.length,
                  itemBuilder: (context, index) {
                    final item = items[index];
                    final isSelected = isSplit && item.fingerprint == selectedFp;
                    final unread = item.peer?.unreadCount ?? 0;
                    final isPaired = item.peer?.trusted == true;
                    final isFav = item.peer?.favorite == true;
                    final preview = item.peer?.lastMessagePreview;
                    final groupTag = item.peer?.groupName;

                    final tile = ListTile(
                      dense: isSplit,
                      visualDensity: isSplit ? VisualDensity.compact : VisualDensity.standard,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                      selected: isSelected,
                      selectedTileColor: theme.colorScheme.secondaryContainer.withValues(alpha: 0.5),
                      leading: Stack(
                        children: [
                          CircleAvatar(
                            radius: isSplit ? 18 : 20,
                            backgroundColor: item.onlineDevice != null
                                ? theme.colorScheme.primaryContainer
                                : theme.colorScheme.surfaceContainerHighest,
                            child: Icon(
                              Icons.devices_rounded,
                              size: isSplit ? 18 : 20,
                              color: item.onlineDevice != null
                                  ? theme.colorScheme.onPrimaryContainer
                                  : theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          Positioned(
                            right: 0,
                            bottom: 0,
                            child: Container(
                              width: 10,
                              height: 10,
                              decoration: BoxDecoration(
                                color: item.onlineDevice != null ? Colors.green : Colors.grey,
                                shape: BoxShape.circle,
                                border: Border.all(color: theme.colorScheme.surface, width: 2),
                              ),
                            ),
                          ),
                        ],
                      ),
                      title: Row(
                        children: [
                          Expanded(
                            child: Text(
                              item.alias,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontWeight: FontWeight.w600),
                            ),
                          ),
                          if (isFav)
                            const Padding(
                              padding: EdgeInsets.only(left: 3),
                              child: Icon(Icons.star_rounded, size: 14, color: Colors.amber),
                            ),
                          if (isPaired)
                            const Padding(
                              padding: EdgeInsets.only(left: 3),
                              child: Icon(Icons.verified_user, size: 14, color: Colors.green),
                            ),
                        ],
                      ),
                      subtitle: Text(
                        [
                          if (groupTag != null && groupTag.isNotEmpty) '[$groupTag]',
                          (preview != null && preview.isNotEmpty)
                              ? preview
                              : (item.onlineDevice != null ? '在线 · 点击对话或远控' : (item.peer?.lastIp ?? '离线')),
                        ].join(' '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: unread > 0 ? Badge.count(count: unread) : null,
                      onTap: () => _onTapPeer(context, item, isSplit),
                      onLongPress: () => _showPeerContextMenu(context, item),
                    );
                    return isSplit
                        ? GestureDetector(
                            onSecondaryTapUp: (d) => _showPeerContextMenu(context, item, globalPos: d.globalPosition),
                            child: tile,
                          )
                        : tile;
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildEmptyRightPane(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.forum_outlined, size: 68, color: theme.colorScheme.outline),
            const SizedBox(height: 14),
            Text('在左侧选择一个设备开始对话、互传或远程控制', style: theme.textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(
              '进入对话后左侧列表将自动收起为窄图标栏，最大化聊天空间',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

class _PeerListItem {
  final String fingerprint;
  final String alias;
  final String? deviceModel;
  final Device? onlineDevice;
  final ChatPeer? peer;

  const _PeerListItem({
    required this.fingerprint,
    required this.alias,
    this.deviceModel,
    this.onlineDevice,
    this.peer,
  });
}
