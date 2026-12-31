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
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/quick_share/quick_share_dialog.dart';
import 'package:localsend_app/remote/remote_provider.dart';
import 'package:localsend_app/remote/widgets/manual_connect_dialog.dart';
import 'package:localsend_app/remote/widgets/remote_session_page.dart';
import 'package:localsend_app/ui/linksend_motion.dart';
import 'package:localsend_app/util/native/platform_check.dart';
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
  List<String> _peerCustomOrder = const [];
  Timer? _presenceHeartbeatTimer;

  @override
  void initState() {
    super.initState();
    ensureRef((ref) async {
      try {
        final savedOrder = ref.read(persistenceProvider).getPeerCustomOrder();
        if (mounted && savedOrder.isNotEmpty) {
          setState(() => _peerCustomOrder = savedOrder);
        }
      } catch (_) {}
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
      if (_selectedGroupFilter == '__ONLINE__' && online == null) {
        continue;
      }
      if (_selectedGroupFilter == '__FAV__' && stored?.favorite != true) {
        continue;
      }
      if (_selectedGroupFilter != '__ALL__' &&
          _selectedGroupFilter != '__ONLINE__' &&
          _selectedGroupFilter != '__FAV__' &&
          stored?.groupName != _selectedGroupFilter) {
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

    final orderIndex = <String, int>{
      for (int i = 0; i < _peerCustomOrder.length; i++) _peerCustomOrder[i]: i,
    };

    items.sort((a, b) {
      final aOrder = orderIndex[a.fingerprint];
      final bOrder = orderIndex[b.fingerprint];
      if (aOrder != null || bOrder != null) {
        if (aOrder == null) return 1;
        if (bOrder == null) return -1;
        if (aOrder != bOrder) return aOrder.compareTo(bOrder);
      }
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
        // Auto-collapse into a 64px icon strip once a chat is open, unless expanded or sharing files.
        final showCollapsedRail = selectedFp != null && !_sidebarExpanded && pendingShare == null;
        final expandedSidebarWidth = constraints.maxWidth >= 840 ? 276.0 : 244.0;
        final glass = LinkSendGlassColors.of(context);

        return Row(
          children: [
            AnimatedContainer(
              duration: LinkSendMotion.layout,
              curve: LinkSendMotion.fluidLayout,
              width: showCollapsedRail ? 64 : expandedSidebarWidth,
              child: showCollapsedRail
                  ? _buildCollapsedPeerRail(context, remoteSessions, items, selectedFp)
                  : ExcludeSemantics(
                      excluding: showCollapsedRail,
                      child: FocusScope(
                        canRequestFocus: !showCollapsedRail,
                        child: IgnorePointer(
                          ignoring: showCollapsedRail,
                          child: ClipRect(
                            child: OverflowBox(
                              alignment: AlignmentDirectional.topStart,
                              minWidth: expandedSidebarWidth,
                              maxWidth: expandedSidebarWidth,
                              child: _buildPeerListPane(context, chatState, remoteSessions, items, groups, true),
                            ),
                          ),
                        ),
                      ),
                    ),
            ),
            Container(width: 1, color: glass.borderColor),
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
    final glass = LinkSendGlassColors.of(context);
    final otherUnread = items
        .where((e) => e.fingerprint != selectedFp)
        .fold<int>(0, (sum, e) => sum + (e.peer?.unreadCount ?? 0));

    return LinkSendGlassSurface(
      enableBlur: false,
      borderRadius: BorderRadius.zero,
      showSpecularSheen: false,
      border: const Border(),
      child: Column(
        children: [
          const SizedBox(height: 10),
          IconButton(
            tooltip: '展开对话列表',
            icon: otherUnread > 0
                ? Badge(
                    label: NumberFlowText('$otherUnread', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
                    child: const Icon(Icons.view_sidebar_outlined),
                  )
                : const Icon(Icons.view_sidebar_outlined),
            onPressed: () => setState(() => _sidebarExpanded = true),
          ),
          Divider(height: 14, indent: 12, endIndent: 12, color: glass.borderColor),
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

                Widget avatar = AnimatedContainer(
                  duration: LinkSendMotion.fast,
                  curve: LinkSendMotion.snappy,
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: isSelected
                        ? LinearGradient(colors: [glass.accent, glass.accentSecondary])
                        : null,
                    color: isSelected
                        ? null
                        : (isOnline ? theme.colorScheme.primaryContainer : theme.colorScheme.surfaceContainerHighest),
                    border: Border.all(
                      color: isSelected ? glass.accent : glass.borderColor,
                      width: isSelected ? 1.6 : 1,
                    ),
                    boxShadow: isSelected
                        ? [
                            BoxShadow(
                              color: glass.accent.withValues(alpha: 0.35),
                              blurRadius: 10,
                            ),
                          ]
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
                      child: OnlineStatusDot(online: isOnline, size: 11, borderColor: glass.glassFillStrong),
                    ),
                    if (unread > 0)
                      Positioned(
                        right: -5,
                        top: -5,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                          decoration: BoxDecoration(
                            color: glass.accent,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: NumberFlowText(
                            '$unread',
                            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: theme.colorScheme.onPrimary),
                          ),
                        ),
                      ),
                  ],
                );

                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Center(
                    child: Tooltip(
                      message: '${item.alias}${item.onlineDevice?.ip != null ? ' (${item.onlineDevice!.ip})' : ''}',
                      child: TactilePress(
                        scale: 0.92,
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
                  ),
                );
              },
            ),
          ),
          Divider(height: 14, indent: 12, endIndent: 12, color: glass.borderColor),
          if (remoteSessions.isNotEmpty)
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: '返回活跃远控会话 (${remoteSessions.length})',
              icon: Badge(
                label: NumberFlowText('${remoteSessions.length}', style: const TextStyle(fontSize: 11)),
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
          const SizedBox(height: 10),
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
    final glass = LinkSendGlassColors.of(context);
    final selectedFp = chatState.selectedPeerFingerprint;
    final pendingShare = chatState.pendingSharePayload;
    final hasAnyFav = chatState.peers.values.any((p) => p.favorite);
    final onlineCount = items.where((e) => e.onlineDevice != null).length;
    final compactHeaderIcons = isSplit || checkPlatformIsDesktop();

    return Column(
      children: [
        LinkSendGlassSurface(
          enableBlur: true,
          borderRadius: BorderRadius.zero,
          border: Border(bottom: BorderSide(color: glass.borderColor, width: 1)),
          padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  color: glass.accent.withValues(alpha: 0.12),
                  border: Border.all(color: glass.accent.withValues(alpha: 0.25)),
                ),
                child: Assets.img.logo128.image(width: 20, height: 20),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: isSplit
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'LinkSend',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.2,
                              height: 1.1,
                            ),
                          ),
                          if (onlineCount > 0)
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                OnlineStatusDot(online: true, size: 7, borderColor: glass.glassFillStrong),
                                const SizedBox(width: 4),
                                NumberFlowText(
                                  '$onlineCount 在线',
                                  style: theme.textTheme.labelMedium?.copyWith(
                                    fontWeight: FontWeight.w600,
                                    color: glass.onlineText,
                                    height: 1.15,
                                  ),
                                ),
                              ],
                            ),
                        ],
                      )
                    : Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              'LinkSend',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                                letterSpacing: -0.2,
                              ),
                            ),
                          ),
                          if (onlineCount > 0) ...[
                            const SizedBox(width: 8),
                            OnlineStatusDot(online: true, size: 8, borderColor: glass.glassFillStrong),
                            const SizedBox(width: 4),
                            NumberFlowText(
                              '$onlineCount 在线',
                              style: theme.textTheme.labelMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                                color: glass.onlineText,
                              ),
                            ),
                          ],
                        ],
                      ),
              ),
              if (remoteSessions.isNotEmpty)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: '返回活跃远控会话 (${remoteSessions.length})',
                  icon: Badge(
                    label: NumberFlowText('${remoteSessions.length}', style: const TextStyle(fontSize: 11)),
                    child: const Icon(Icons.desktop_windows_rounded, size: 19),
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
                visualDensity: compactHeaderIcons ? VisualDensity.compact : VisualDensity.standard,
                padding: compactHeaderIcons ? const EdgeInsets.all(6) : const EdgeInsets.all(8),
                constraints: compactHeaderIcons ? const BoxConstraints(minWidth: 32, minHeight: 32) : null,
                tooltip: '局域网临时扫码快传（免装 App）',
                icon: const Icon(Icons.qr_code_2_rounded, size: 19),
                onPressed: () => QuickShareDialog.open(context),
              ),
              IconButton(
                visualDensity: compactHeaderIcons ? VisualDensity.compact : VisualDensity.standard,
                padding: compactHeaderIcons ? const EdgeInsets.all(6) : const EdgeInsets.all(8),
                constraints: compactHeaderIcons ? const BoxConstraints(minWidth: 32, minHeight: 32) : null,
                tooltip: '手动输入 IP / 主机名连接（支持跨网段与 VPN）',
                icon: const Icon(Icons.add_link_rounded, size: 19),
                onPressed: () => _openManualConnect(context, isSplit),
              ),
              IconButton(
                visualDensity: compactHeaderIcons ? VisualDensity.compact : VisualDensity.standard,
                padding: compactHeaderIcons ? const EdgeInsets.all(6) : const EdgeInsets.all(8),
                constraints: compactHeaderIcons ? const BoxConstraints(minWidth: 32, minHeight: 32) : null,
                tooltip: '扫描局域网设备',
                icon: const Icon(Icons.refresh_rounded, size: 19),
                onPressed: () {
                  ref.global.dispatchAsync(StartSmartScan()); // ignore: discarded_futures
                },
              ),
              IconButton(
                visualDensity: compactHeaderIcons ? VisualDensity.compact : VisualDensity.standard,
                padding: compactHeaderIcons ? const EdgeInsets.all(6) : const EdgeInsets.all(8),
                constraints: compactHeaderIcons ? const BoxConstraints(minWidth: 32, minHeight: 32) : null,
                tooltip: '设置',
                icon: const Icon(Icons.settings_outlined, size: 19),
                onPressed: () => _openSettings(context),
              ),
              if (isSplit && selectedFp != null)
                IconButton(
                  visualDensity: compactHeaderIcons ? VisualDensity.compact : VisualDensity.standard,
                  padding: compactHeaderIcons ? const EdgeInsets.all(6) : const EdgeInsets.all(8),
                  constraints: compactHeaderIcons ? const BoxConstraints(minWidth: 32, minHeight: 32) : null,
                  tooltip: '收起对话列表',
                  icon: const Icon(Icons.chevron_left_rounded, size: 21),
                  onPressed: () => setState(() => _sidebarExpanded = false),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: SlidingSegmentedPill<String>(
            selectedValue: _selectedGroupFilter,
            onChanged: (next) => setState(() => _selectedGroupFilter = next),
            options: [
              const SlidingSegmentOption<String>(value: '__ALL__', label: '全部'),
              const SlidingSegmentOption<String>(value: '__ONLINE__', label: '在线'),
              if (hasAnyFav) const SlidingSegmentOption<String>(value: '__FAV__', label: '收藏'),
              for (final g in groups) SlidingSegmentOption<String>(value: g, label: g),
            ],
          ),
        ),
        if (pendingShare != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 2),
            child: LinkSendGlassSurface(
              borderRadius: BorderRadius.circular(14),
              color: theme.colorScheme.tertiaryContainer.withValues(alpha: 0.85),
              border: Border.all(color: glass.accent.withValues(alpha: 0.35)),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  Icon(Icons.share_rounded, size: 17, color: theme.colorScheme.onTertiaryContainer),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '点击下方在线设备，立即发送分享内容',
                      style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onTertiaryContainer),
                    ),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.close, size: 17, color: theme.colorScheme.onTertiaryContainer),
                    onPressed: () => ref.notifier(chatProvider).setPendingSharePayload(null),
                  ),
                ],
              ),
            ),
          ),
        Expanded(
          child: items.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: LinkSendGlassSurface(
                      borderRadius: BorderRadius.circular(20),
                      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 56,
                            height: 56,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: glass.accent.withValues(alpha: 0.14),
                              border: Border.all(color: glass.accent.withValues(alpha: 0.32)),
                            ),
                            child: Icon(Icons.wifi_tethering_rounded, size: 28, color: glass.accent),
                          ),
                          const SizedBox(height: 14),
                          Text('正在搜索局域网设备...', style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
                          const SizedBox(height: 12),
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
                  ),
                )
              : Builder(
                  builder: (context) {
                    final canReorder = _selectedGroupFilter == '__ALL__' && items.length > 1;
                    final isDesktop = checkPlatformIsDesktop();

                    Widget buildPeerTile(int index) {
                      final item = items[index];
                      final isSelected = isSplit && item.fingerprint == selectedFp;
                      final unread = item.peer?.unreadCount ?? 0;
                      final isPaired = item.peer?.trusted == true;
                      final isFav = item.peer?.favorite == true;
                      final preview = item.peer?.lastMessagePreview;
                      final groupTag = item.peer?.groupName;
                      final isOnline = item.onlineDevice != null;

                      final tile = Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: TactilePress(
                          scale: 0.985,
                          child: AnimatedContainer(
                            duration: LinkSendMotion.effectiveDuration(context, LinkSendMotion.fast),
                            curve: LinkSendMotion.snappy,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(14),
                              color: isSelected
                                  ? glass.accent.withValues(alpha: theme.brightness == Brightness.dark ? 0.16 : 0.12)
                                  : glass.glassFillStrong,
                              border: Border.all(
                                color: isSelected ? glass.accent.withValues(alpha: 0.55) : glass.borderColor,
                                width: 1,
                              ),
                            ),
                            child: Material(
                              color: Colors.transparent,
                              child: InkWell(
                                borderRadius: BorderRadius.circular(14),
                                onTap: () => _onTapPeer(context, item, isSplit),
                                onLongPress: () => _showPeerContextMenu(context, item),
                                child: Padding(
                                  padding: EdgeInsets.fromLTRB(12, isSplit ? 8 : 11, canReorder ? 4 : 12, isSplit ? 8 : 11),
                                  child: Row(
                                    children: [
                                      Stack(
                                        clipBehavior: Clip.none,
                                        children: [
                                          Container(
                                            width: isSplit ? 38 : 42,
                                            height: isSplit ? 38 : 42,
                                            decoration: BoxDecoration(
                                              shape: BoxShape.circle,
                                              color: isOnline
                                                  ? theme.colorScheme.primaryContainer
                                                  : theme.colorScheme.surfaceContainerHighest,
                                              border: Border.all(
                                                color: isOnline
                                                    ? glass.accent.withValues(alpha: 0.4)
                                                    : glass.borderColor,
                                              ),
                                            ),
                                            alignment: Alignment.center,
                                            child: Icon(
                                              Icons.devices_rounded,
                                              size: isSplit ? 19 : 21,
                                              color: isOnline
                                                  ? theme.colorScheme.onPrimaryContainer
                                                  : theme.colorScheme.onSurfaceVariant,
                                            ),
                                          ),
                                          Positioned(
                                            right: -1,
                                            bottom: -1,
                                            child: OnlineStatusDot(
                                              online: isOnline,
                                              size: 11,
                                              borderColor: isSelected
                                                  ? theme.colorScheme.surfaceContainerHigh
                                                  : glass.glassFillStrong,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Row(
                                              children: [
                                                Expanded(
                                                  child: Text(
                                                    item.alias,
                                                    maxLines: 1,
                                                    overflow: TextOverflow.ellipsis,
                                                    style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                                                  ),
                                                ),
                                                if (isFav)
                                                  const Padding(
                                                    padding: EdgeInsets.only(left: 3),
                                                    child: Icon(Icons.star_rounded, size: 14, color: Colors.amber),
                                                  ),
                                                if (isPaired)
                                                  Padding(
                                                    padding: const EdgeInsets.only(left: 3),
                                                    child: Icon(Icons.verified_user_rounded, size: 14, color: glass.onlineEmerald),
                                                  ),
                                              ],
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              [
                                                if (groupTag != null && groupTag.isNotEmpty) '[$groupTag]',
                                                (preview != null && preview.isNotEmpty)
                                                    ? preview
                                                    : (isOnline ? '在线 · 点击对话或远控' : (item.peer?.lastIp ?? '离线')),
                                              ].join(' '),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: theme.textTheme.bodySmall?.copyWith(
                                                color: theme.colorScheme.onSurfaceVariant,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      if (unread > 0) ...[
                                        const SizedBox(width: 8),
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                          decoration: BoxDecoration(
                                            color: glass.accent,
                                            borderRadius: BorderRadius.circular(999),
                                          ),
                                          child: NumberFlowText(
                                            '$unread',
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w700,
                                              color: theme.colorScheme.onPrimary,
                                            ),
                                          ),
                                        ),
                                      ],
                                      if (canReorder)
                                        ReorderableDragStartListener(
                                          index: index,
                                          child: Tooltip(
                                            message: '拖动排序',
                                            child: Semantics(
                                              label: '拖动调整 ${item.alias} 排序',
                                              child: MouseRegion(
                                                cursor: SystemMouseCursors.grab,
                                                child: ConstrainedBox(
                                                  constraints: BoxConstraints(
                                                    minWidth: isDesktop ? 28 : 48,
                                                    minHeight: isDesktop ? 32 : 48,
                                                  ),
                                                  child: Center(
                                                    widthFactor: 1.0,
                                                    heightFactor: 1.0,
                                                    child: Icon(
                                                      Icons.drag_indicator_rounded,
                                                      size: 18,
                                                      color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.55),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                      final wrapped = isSplit
                          ? GestureDetector(
                              onSecondaryTapUp: (d) => _showPeerContextMenu(context, item, globalPos: d.globalPosition),
                              child: tile,
                            )
                          : tile;
                      return KeyedSubtree(
                        key: ValueKey('peer_${item.fingerprint}'),
                        child: wrapped,
                      );
                    }

                    if (!canReorder) {
                      return ListView.builder(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                        itemCount: items.length,
                        itemBuilder: (context, index) => buildPeerTile(index),
                      );
                    }

                    return ReorderableListView.builder(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                      buildDefaultDragHandles: false,
                      itemCount: items.length,
                      proxyDecorator: (child, index, animation) {
                        final disableAnimations = MediaQuery.disableAnimationsOf(context);
                        return AnimatedBuilder(
                          animation: animation,
                          builder: (context, c) {
                            final t = disableAnimations ? 1.0 : Curves.easeOut.transform(animation.value);
                            return Transform.scale(
                              scale: 1.0 + 0.02 * t,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(
                                    color: glass.accent.withValues(alpha: 0.72 * t),
                                    width: 1.2,
                                  ),
                                  boxShadow: [
                                    BoxShadow(
                                      color: glass.accent.withValues(alpha: 0.28 * t),
                                      blurRadius: 16 * t,
                                      offset: Offset(0, 6 * t),
                                    ),
                                    BoxShadow(
                                      color: Colors.black.withValues(alpha: 0.22 * t),
                                      blurRadius: 12 * t,
                                      offset: Offset(0, 4 * t),
                                    ),
                                  ],
                                ),
                                child: c,
                              ),
                            );
                          },
                          child: child,
                        );
                      },
                      onReorder: (oldIndex, newIndex) {
                        if (newIndex > oldIndex) {
                          newIndex -= 1;
                        }
                        if (oldIndex == newIndex) return;
                        final nextOrder = items.map((e) => e.fingerprint).toList();
                        final moved = nextOrder.removeAt(oldIndex);
                        nextOrder.insert(newIndex, moved);
                        setState(() => _peerCustomOrder = nextOrder);
                        try {
                          unawaited(ref.read(persistenceProvider).setPeerCustomOrder(nextOrder));
                        } catch (_) {}
                      },
                      itemBuilder: (context, index) => buildPeerTile(index),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildEmptyRightPane(BuildContext context) {
    final theme = Theme.of(context);
    final glass = LinkSendGlassColors.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: LinkSendGlassSurface(
          borderRadius: BorderRadius.circular(24),
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 68,
                height: 68,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: glass.accent.withValues(alpha: 0.14),
                  border: Border.all(color: glass.accent.withValues(alpha: 0.30)),
                ),
                child: Icon(Icons.forum_outlined, size: 32, color: glass.accent),
              ),
              const SizedBox(height: 16),
              Text(
                '在左侧选择一个设备开始对话、互传或远程控制',
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              Text(
                '进入对话后左侧列表将自动收起为窄图标栏，最大化聊天空间',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ],
          ),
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
