import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:localsend_app/chat/chat_bubble.dart';
import 'package:localsend_app/chat/chat_drop_zone.dart';
import 'package:localsend_app/chat/chat_models.dart';
import 'package:localsend_app/chat/chat_provider.dart';
import 'package:localsend_app/chat/recent_downloads_sheet.dart';
import 'package:localsend_app/clipboard/clipboard_history_sheet.dart';
import 'package:localsend_app/clipboard/clipboard_sync_provider.dart';
import 'package:localsend_app/desktop/desktop_ipc_bridge.dart';
import 'package:localsend_app/model/cross_file.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/remote/remote_models.dart';
import 'package:localsend_app/remote/remote_provider.dart';
import 'package:localsend_app/remote/remote_wol.dart';
import 'package:localsend_app/remote/widgets/manual_connect_dialog.dart';
import 'package:localsend_app/remote/widgets/remote_camera_voice_page.dart';
import 'package:localsend_app/remote/widgets/remote_file_manager_page.dart';
import 'package:localsend_app/remote/widgets/remote_session_page.dart';
import 'package:localsend_app/remote/widgets/remote_terminal_page.dart';
import 'package:localsend_app/ui/linksend_motion.dart';
import 'package:localsend_app/util/native/android_native_bridge.dart';
import 'package:localsend_app/util/native/cross_file_converters.dart';
import 'package:localsend_app/util/native/platform_check.dart';
import 'package:localsend_app/util/ui/snackbar.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:refena_flutter/refena_flutter.dart';

class ChatConversationView extends StatefulWidget {
  final String peerFingerprint;
  final bool showBackButton;

  const ChatConversationView({
    required this.peerFingerprint,
    this.showBackButton = false,
    super.key,
  });

  @override
  State<ChatConversationView> createState() => _ChatConversationViewState();
}

class _ChatConversationViewState extends State<ChatConversationView> with Refena {
  final _textController = TextEditingController();
  final _scrollController = ScrollController();
  final _focusNode = FocusNode();
  String? _lastNewestMessageId;
  int _lastMessageCount = 0;
  bool _launchingRemote = false;
  bool _photoSyncActive = false;
  DateTime? _photoSyncExpiresAt;
  Timer? _photoSyncTicker;

  @override
  void didUpdateWidget(covariant ChatConversationView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.peerFingerprint != widget.peerFingerprint) {
      if (_photoSyncActive) {
        unawaited(_stopPhotoSync(notifyUser: false));
      }
      _lastNewestMessageId = null;
      _lastMessageCount = 0;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scrollController.hasClients) {
          _scrollController.jumpTo(0);
        }
      });
    }
  }

  @override
  void dispose() {
    _photoSyncTicker?.cancel();
    if (_photoSyncActive) {
      AndroidNativeBridge.instance.setAutoPhotoCallback(null);
      AndroidNativeBridge.instance.setAutoPhotoStoppedCallback(null);
      unawaited(AndroidNativeBridge.instance.stopPhotoSync());
    }
    _textController.dispose();
    _scrollController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _togglePhotoSync() async {
    if (!Platform.isAndroid) return;
    if (_photoSyncActive) {
      await _stopPhotoSync(notifyUser: true);
      return;
    }

    final target = _resolveOnlineDevice() ?? DesktopIpcBridge.resolveTargetDevice(ref, widget.peerFingerprint);
    if (target == null) {
      if (mounted) {
        context.showSnackBar('对方当前不在线，无法开启随拍随传');
      }
      return;
    }

    final granted = await AndroidNativeBridge.instance.startPhotoSync();
    if (!granted) {
      if (mounted) {
        context.showSnackBar('需要相册读取权限才能开启随拍随传');
      }
      return;
    }

    AndroidNativeBridge.instance.setAutoPhotoCallback(_onAutoPhotoCaptured);
    AndroidNativeBridge.instance.setAutoPhotoStoppedCallback(() {
      if (mounted && _photoSyncActive) {
        _photoSyncTicker?.cancel();
        setState(() {
          _photoSyncActive = false;
          _photoSyncExpiresAt = null;
        });
        context.showSnackBar('随拍随传已达到 15 分钟自动关闭');
      }
    });

    _photoSyncTicker?.cancel();
    _photoSyncTicker = Timer.periodic(const Duration(seconds: 15), (_) {
      if (!mounted || !_photoSyncActive) return;
      final exp = _photoSyncExpiresAt;
      if (exp != null && DateTime.now().isAfter(exp)) {
        unawaited(_stopPhotoSync(notifyUser: true, autoExpired: true));
      } else {
        setState(() {});
      }
    });

    if (mounted) {
      setState(() {
        _photoSyncActive = true;
        _photoSyncExpiresAt = DateTime.now().add(const Duration(minutes: 15));
      });
      context.showSnackBar('随拍随传已开启：新拍摄照片与截图将自动发送给对方（15 分钟自动关闭）');
    }
  }

  Future<void> _stopPhotoSync({bool notifyUser = false, bool autoExpired = false}) async {
    _photoSyncTicker?.cancel();
    _photoSyncTicker = null;
    AndroidNativeBridge.instance.setAutoPhotoCallback(null);
    AndroidNativeBridge.instance.setAutoPhotoStoppedCallback(null);
    await AndroidNativeBridge.instance.stopPhotoSync();
    if (mounted) {
      setState(() {
        _photoSyncActive = false;
        _photoSyncExpiresAt = null;
      });
      if (notifyUser) {
        context.showSnackBar(autoExpired ? '随拍随传已达到 15 分钟自动关闭' : '已关闭随拍随传');
      }
    }
  }

  void _onAutoPhotoCaptured(String filePath) {
    if (!mounted || !_photoSyncActive) return;
    final target = _resolveOnlineDevice() ?? DesktopIpcBridge.resolveTargetDevice(ref, widget.peerFingerprint);
    if (target == null) return;
    unawaited(
      ref.notifier(chatProvider).sendDroppedPayload(
            target: target,
            payload: DroppedChatPayload(filePaths: [filePath]),
          ),
    );
    _scrollToBottom();
  }

  int _remainingPhotoSyncMinutes() {
    final exp = _photoSyncExpiresAt;
    if (exp == null) return 0;
    final secs = exp.difference(DateTime.now()).inSeconds;
    if (secs <= 0) return 0;
    return (secs / 60).ceil();
  }

  void _scrollToBottom({bool immediate = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      if (immediate || _scrollController.offset > 600) {
        _scrollController.jumpTo(0);
      } else {
        unawaited(
          _scrollController.animateTo(
            0,
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOut,
          ),
        );
      }
    });
  }

  Device? _findOnlineDevice(Map<String, Device> devices) {
    final direct = devices[widget.peerFingerprint];
    if (direct != null) return direct;
    final norm = widget.peerFingerprint.toUpperCase();
    for (final entry in devices.entries) {
      if (entry.key.toUpperCase() == norm) {
        return entry.value;
      }
    }
    return null;
  }

  Device? _resolveOnlineDevice() {
    return _findOnlineDevice(ref.read(nearbyDevicesProvider).devices);
  }

  Future<void> _launchRemoteTool(RemoteToolType tool) async {
    if (_launchingRemote) {
      return;
    }
    final normFp = widget.peerFingerprint.toUpperCase();
    final peer = ref.read(chatProvider).peers[normFp] ?? ref.read(chatProvider).peers[widget.peerFingerprint];
    final online = _resolveOnlineDevice();
    final alias = online?.alias ?? peer?.alias ?? '目标设备';

    if (tool == RemoteToolType.wol) {
      final mac = peer?.macAddress;
      if (mac == null || mac.isEmpty) {
        if (mounted) {
          context.showSnackBar('请先在设备管理中填写该设备的网卡 MAC 地址（或先在线配对一次自动获取）');
          await showDialog<void>(
            context: context,
            builder: (_) => PeerOrganizationDialog(
              fingerprint: widget.peerFingerprint,
              currentAlias: alias,
              existingPeer: peer,
            ),
          );
        }
        return;
      }
      try {
        await WakeOnLanService.wake(macAddress: mac, lastKnownIp: online?.ip ?? peer?.lastIp);
        if (mounted) {
          context.showSnackBar('已向 $alias ($mac) 发送局域网唤醒魔术包');
        }
      } catch (e) {
        if (mounted) {
          context.showSnackBar('发送唤醒包失败：$e');
        }
      }
      return;
    }

    final targetIp = online?.ip ?? peer?.lastIp;
    if (targetIp == null || targetIp.isEmpty) {
      if (mounted) {
        context.showSnackBar('对方当前不在线且无历史直连地址');
      }
      return;
    }

    setState(() => _launchingRemote = true);
    final isAlreadyPaired = peer?.trusted == true && peer?.pairToken != null && peer!.pairToken!.isNotEmpty;
    if (!isAlreadyPaired && mounted) {
      context.showSnackBar('正在请求与「$alias」首次配对，请在对方设备上点击「同意并配对」...');
    }

    try {
      final session = await ref.notifier(remoteProvider).ensurePairedAndOpenSession(
            peerFingerprint: widget.peerFingerprint,
            overrideHost: targetIp,
            overrideRemotePort: peer?.remotePort ?? kDefaultRemotePort,
            autoStartDesktop: tool == RemoteToolType.desktop,
          );
      if (!mounted) {
        return;
      }
      switch (tool) {
        case RemoteToolType.desktop:
          await Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => RemoteSessionPage(initialSessionId: session.sessionId)),
          );
        case RemoteToolType.files:
          await Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => RemoteFileManagerPage(session: session)),
          );
        case RemoteToolType.terminal:
          await Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => RemoteTerminalPage(session: session)),
          );
        case RemoteToolType.camera:
          await Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => RemoteCameraVoicePage(session: session)),
          );
        case RemoteToolType.wol:
          break;
      }
    } catch (e) {
      if (mounted) {
        context.showSnackBar('远程连接未能建立：$e');
      }
    } finally {
      if (mounted) {
        setState(() => _launchingRemote = false);
      }
    }
  }

  Future<void> _sendCurrentText() async {
    final text = _textController.text.trim();
    if (text.isEmpty) {
      return;
    }
    final target = _resolveOnlineDevice();
    if (target == null) {
      if (mounted) {
        context.showSnackBar('对方当前不在线，无法发送消息');
      }
      return;
    }
    _textController.clear();
    await ref.notifier(chatProvider).sendTextOrLink(target: target, rawText: text);
    _scrollToBottom();
  }

  Future<void> _handleDroppedPayload(DroppedChatPayload payload) async {
    final target = _resolveOnlineDevice();
    if (target == null) {
      if (mounted) {
        context.showSnackBar('对方当前不在线，请等待设备上线后再拖入发送');
      }
      return;
    }
    await ref.notifier(chatProvider).sendDroppedPayload(target: target, payload: payload);
    _scrollToBottom();
  }

  Future<void> _handleSmartPaste() async {
    final payload = await readClipboardAsDroppedPayload();
    if (payload.isEmpty) {
      if (mounted) {
        context.showSnackBar('剪贴板为空');
      }
      return;
    }

    if (payload.filePaths.isNotEmpty || payload.directoryPaths.isNotEmpty || payload.inlineImages.isNotEmpty) {
      await _handleDroppedPayload(payload);
      return;
    }

    final text = payload.text ?? payload.url ?? '';
    if (text.isNotEmpty) {
      final sel = _textController.selection;
      final current = _textController.text;
      if (sel.isValid && sel.start >= 0 && sel.end >= sel.start) {
        _textController.text = current.replaceRange(sel.start, sel.end, text);
        _textController.selection = TextSelection.collapsed(offset: sel.start + text.length);
      } else {
        _textController.text = '$current$text';
        _textController.selection = TextSelection.collapsed(offset: _textController.text.length);
      }
    }
  }

  Future<void> _pickAndSendImages() async {
    final target = _resolveOnlineDevice();
    if (target == null) {
      if (mounted) {
        context.showSnackBar('对方当前不在线');
      }
      return;
    }
    final picker = ImagePicker();
    final picked = await picker.pickMultiImage();
    if (picked.isEmpty) {
      return;
    }
    final files = <CrossFile>[];
    for (final xFile in picked) {
      files.add(await CrossFileConverters.convertXFile(xFile));
    }
    await ref.notifier(chatProvider).sendFiles(target: target, files: files);
    _scrollToBottom();
  }

  Future<void> _sendLocalPaths(Device target, List<String> paths) async {
    if (paths.isEmpty) return;
    final files = <CrossFile>[];
    for (final path in paths) {
      files.add(await CrossFileConverters.convertXFile(XFile(path)));
    }
    if (files.isNotEmpty) {
      await ref.notifier(chatProvider).sendFiles(target: target, files: files);
      _scrollToBottom();
    }
  }

  Future<void> _pickAndSendFilesFromSystem(Device target) async {
    final picked = await openFiles();
    if (picked.isEmpty) {
      return;
    }
    final files = <CrossFile>[];
    for (final xFile in picked) {
      files.add(await CrossFileConverters.convertXFile(xFile));
    }
    if (files.isNotEmpty) {
      await ref.notifier(chatProvider).sendFiles(target: target, files: files);
      _scrollToBottom();
    }
  }

  Future<void> _pickAndSendFiles() async {
    final target = _resolveOnlineDevice();
    if (target == null) {
      if (mounted) {
        context.showSnackBar('对方当前不在线');
      }
      return;
    }
    if (Platform.isAndroid) {
      final selectedPaths = await showRecentDownloadsSheet(
        context: context,
        onOpenSystemPicker: () => _pickAndSendFilesFromSystem(target),
      );
      if (selectedPaths != null && selectedPaths.isNotEmpty) {
        await _sendLocalPaths(target, selectedPaths);
      }
      return;
    }
    await _pickAndSendFilesFromSystem(target);
  }

  Future<void> _openClipboardHistoryForInput() async {
    final clipState = ref.read(clipboardSyncProvider);
    if (!clipState.historyEnabled && clipState.history.isEmpty) {
      if (mounted) {
        context.showSnackBar('请先在「设置 → 剪贴板同步与历史」中开启加密剪贴板历史');
      }
      return;
    }
    final picked = await showClipboardHistorySheet(context: context, insertMode: true);
    if (picked != null && picked.isNotEmpty && mounted) {
      final current = _textController.text;
      final selection = _textController.selection;
      if (selection.isValid && selection.start >= 0 && selection.end >= selection.start) {
        final next = current.replaceRange(selection.start, selection.end, picked);
        _textController.text = next;
        _textController.selection = TextSelection.collapsed(offset: selection.start + picked.length);
      } else {
        _textController.text = '$current$picked';
        _textController.selection = TextSelection.collapsed(offset: _textController.text.length);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = LinkSendGlassColors.of(context);
    final chatState = context.watch(chatProvider);
    final onlineDevice = context.watch(nearbyDevicesProvider.select((s) => _findOnlineDevice(s.devices)));
    final normFp = widget.peerFingerprint.toUpperCase();
    final peer = chatState.peers[normFp] ?? chatState.peers[widget.peerFingerprint];
    final messages = chatState.messagesByPeer[normFp] ?? chatState.messagesByPeer[widget.peerFingerprint] ?? const <ChatMessage>[];

    final newestId = messages.isNotEmpty ? messages.last.id : null;
    if (newestId != _lastNewestMessageId || messages.length != _lastMessageCount) {
      final isInitialOpen = _lastMessageCount == 0 && _lastNewestMessageId == null;
      _lastNewestMessageId = newestId;
      _lastMessageCount = messages.length;
      if (!isInitialOpen) {
        _scrollToBottom();
      }
    }

    final alias = onlineDevice?.alias ?? peer?.alias ?? '未知设备';
    final effectiveIp = onlineDevice?.ip ?? peer?.lastIp;
    final isReachable = onlineDevice != null || (effectiveIp != null && effectiveIp.isNotEmpty);
    final subtitle = onlineDevice != null
        ? '在线 · ${onlineDevice.ip ?? ''}${onlineDevice.deviceModel != null ? ' · ${onlineDevice.deviceModel}' : ''}'
        : (effectiveIp != null ? '直连地址 $effectiveIp' : '离线');
    final isPaired = peer?.trusted == true;

    final isDark = theme.brightness == Brightness.dark;
    return ChatDropZone(
      enabled: checkPlatformIsDesktop(),
      onDropPayload: _handleDroppedPayload,
      child: Stack(
        children: [
          if (isDark)
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: RadialGradient(
                      center: const Alignment(0.75, -0.85),
                      radius: 1.15,
                      colors: [
                        glass.ambientGlow.withValues(alpha: 0.24),
                        glass.accentSecondary.withValues(alpha: 0.05),
                        Colors.transparent,
                      ],
                      stops: const [0.0, 0.45, 1.0],
                    ),
                  ),
                ),
              ),
            ),
          Column(
        children: [
          // Frosted Glass Header with one-click Remote Control button & Pairing Status
          LinkSendGlassSurface(
            enableBlur: true,
            blurSigma: 20,
            borderRadius: BorderRadius.zero,
            border: Border(
              bottom: BorderSide(
                color: isDark ? glass.accent.withValues(alpha: 0.22) : glass.borderColor,
                width: 1,
              ),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                if (widget.showBackButton)
                  IconButton(
                    icon: const Icon(Icons.arrow_back_rounded),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: theme.colorScheme.primaryContainer,
                        border: Border.all(
                          color: onlineDevice != null ? glass.accent.withValues(alpha: 0.45) : glass.borderColor,
                        ),
                      ),
                      alignment: Alignment.center,
                      child: Icon(
                        Icons.devices_rounded,
                        size: 20,
                        color: theme.colorScheme.onPrimaryContainer,
                      ),
                    ),
                    Positioned(
                      right: -1,
                      bottom: -1,
                      child: OnlineStatusDot(
                        online: onlineDevice != null,
                        size: 11,
                        borderColor: glass.glassFillStrong,
                      ),
                    ),
                  ],
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              alias,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                            ),
                          ),
                          if (peer?.favorite == true)
                            const Padding(
                              padding: EdgeInsets.only(left: 4),
                              child: Icon(Icons.star_rounded, size: 17, color: Colors.amber),
                            ),
                        ],
                      ),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                if (Platform.isAndroid) ...[
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: _photoSyncActive
                        ? '关闭随拍随传（剩余 ${_remainingPhotoSyncMinutes()} 分钟）'
                        : '随拍随传（15 分钟自动关闭）',
                    icon: Icon(
                      _photoSyncActive ? Icons.camera_alt_rounded : Icons.camera_alt_outlined,
                      color: _photoSyncActive ? glass.accent : null,
                    ),
                    style: _photoSyncActive
                        ? IconButton.styleFrom(
                            backgroundColor: glass.accent.withValues(alpha: 0.18),
                            side: BorderSide(color: glass.accent.withValues(alpha: 0.5)),
                          )
                        : null,
                    onPressed: isReachable || _photoSyncActive ? () => unawaited(_togglePhotoSync()) : null,
                  ),
                  const SizedBox(width: 4),
                ],
                // Prominent Remote Control Glass Pill Button
                TactilePress(
                  enabled: !_launchingRemote && isReachable,
                  scale: 0.95,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      boxShadow: (isReachable && isDark)
                          ? [
                              BoxShadow(
                                color: glass.accent.withValues(alpha: 0.22),
                                blurRadius: 12,
                                offset: const Offset(0, 2),
                              ),
                            ]
                          : null,
                    ),
                    child: FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      backgroundColor: glass.accent.withValues(alpha: isReachable ? (isDark ? 0.22 : 0.16) : 0.08),
                      foregroundColor: isReachable ? glass.accent : theme.colorScheme.onSurfaceVariant,
                      side: BorderSide(
                        color: isReachable ? glass.accent.withValues(alpha: isDark ? 0.58 : 0.45) : glass.borderColor,
                      ),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
                      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
                    ),
                    onPressed: (_launchingRemote || !isReachable) ? null : () => _launchRemoteTool(RemoteToolType.desktop),
                    icon: AnimatedSwitcher(
                      duration: LinkSendMotion.fast,
                      child: _launchingRemote
                          ? SizedBox(
                              key: const ValueKey('remote_loading'),
                              width: 15,
                              height: 15,
                              child: CircularProgressIndicator(strokeWidth: 2, color: glass.accent),
                            )
                          : const Icon(
                              Icons.desktop_windows_rounded,
                              key: ValueKey('remote_icon'),
                              size: 17,
                            ),
                    ),
                    label: const Text('远程'),
                  ),
                  ),
                ),
                const SizedBox(width: 6),
                Tooltip(
                  message: isPaired ? '已双向配对：互传与远程控制均免确认（点击可取消配对）' : '未配对：首次传输或点击远程时同意一次即可完成双向配对',
                  child: TactilePress(
                    scale: 0.95,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(999),
                      onTap: () async {
                        if (isPaired) {
                          final confirm = await showDialog<bool>(
                            context: context,
                            builder: (ctx) => AlertDialog(
                              title: const Text('取消设备配对'),
                              content: Text('取消与「$alias」的配对后，下次收发文件或发起远程控制将重新弹出首次配对确认。'),
                              actions: [
                                TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('保留配对')),
                                FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('取消配对')),
                              ],
                            ),
                          );
                          if (confirm == true) {
                            await ref.notifier(chatProvider).unpairPeer(widget.peerFingerprint, onlineIp: effectiveIp);
                          }
                        } else if (isReachable) {
                          await _launchRemoteTool(RemoteToolType.desktop);
                        }
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: isPaired
                              ? glass.onlineEmerald.withValues(alpha: 0.14)
                              : Colors.transparent,
                          border: Border.all(
                            color: isPaired
                                ? glass.onlineEmerald.withValues(alpha: 0.45)
                                : glass.borderColor,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              isPaired ? Icons.verified_user_rounded : Icons.shield_outlined,
                              size: 15,
                              color: isPaired ? glass.onlineText : theme.colorScheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              isPaired ? '已配对' : '未配对',
                              style: theme.textTheme.labelMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                                color: isPaired ? glass.onlineText : theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: '远程工具与对话选项',
                  onSelected: (value) async {
                      switch (value) {
                        case 'remote_desktop':
                          await _launchRemoteTool(RemoteToolType.desktop);
                        case 'remote_files':
                          await _launchRemoteTool(RemoteToolType.files);
                        case 'remote_terminal':
                          await _launchRemoteTool(RemoteToolType.terminal);
                        case 'remote_camera':
                          await _launchRemoteTool(RemoteToolType.camera);
                        case 'wol':
                          await _launchRemoteTool(RemoteToolType.wol);
                        case 'organize':
                          await showDialog<void>(
                            context: context,
                            builder: (_) => PeerOrganizationDialog(
                              fingerprint: widget.peerFingerprint,
                              currentAlias: alias,
                              existingPeer: peer,
                            ),
                          );
                        case 'clear':
                          await ref.notifier(chatProvider).clearConversation(widget.peerFingerprint);
                      }
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(
                        value: 'remote_desktop',
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.desktop_windows_rounded),
                          title: Text('远程桌面控制'),
                        ),
                      ),
                      PopupMenuItem(
                        value: 'remote_files',
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.folder_shared_outlined),
                          title: Text('远程文件管理'),
                        ),
                      ),
                      PopupMenuItem(
                        value: 'remote_terminal',
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.terminal_rounded),
                          title: Text('远程终端 (Shell)'),
                        ),
                      ),
                      PopupMenuItem(
                        value: 'remote_camera',
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.videocam_outlined),
                          title: Text('远程摄像头与语音'),
                        ),
                      ),
                      PopupMenuItem(
                        value: 'wol',
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.power_settings_new_rounded),
                          title: Text('网络唤醒 (WoL)'),
                        ),
                      ),
                      PopupMenuDivider(),
                      PopupMenuItem(
                        value: 'organize',
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.star_border_rounded),
                          title: Text('收藏、分组与唤醒设置'),
                        ),
                      ),
                      PopupMenuItem(
                        value: 'clear',
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.delete_sweep_outlined),
                          title: Text('清空聊天记录'),
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),

          // Message List
          Expanded(
            child: messages.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: LinkSendGlassSurface(
                        borderRadius: BorderRadius.circular(22),
                        padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 58,
                              height: 58,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: glass.accent.withValues(alpha: 0.14),
                                border: Border.all(color: glass.accent.withValues(alpha: 0.30)),
                              ),
                              child: Icon(Icons.chat_bubble_outline_rounded, size: 28, color: glass.accent),
                            ),
                            const SizedBox(height: 14),
                            Text(
                              '开始与 $alias 对话或远程协助',
                              style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              checkPlatformIsDesktop()
                                  ? '直接将文件、文件夹、图片、文字或链接拖入发送，或点击右上角「远程」一键控制对方设备（仅需首次同意）'
                                  : '发送文字、链接、图片或点击右上角「远程」控制对方设备，首次同意即双向配对',
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                            ),
                          ],
                        ),
                      ),
                    ),
                  )
                : Align(
                    alignment: Alignment.topCenter,
                    child: ListView.builder(
                      controller: _scrollController,
                      reverse: true,
                      shrinkWrap: messages.length <= 8,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      itemCount: messages.length,
                      itemBuilder: (context, index) {
                        final msg = messages[messages.length - 1 - index];
                        return ChatBubble(
                          key: ValueKey(msg.id),
                          message: msg,
                          onRetry: onlineDevice != null ? () => ref.notifier(chatProvider).retryMessage(target: onlineDevice, message: msg) : null,
                          onDelete: ({required deleteLocalFile}) => ref.notifier(chatProvider).deleteMessage(
                                peerFingerprint: widget.peerFingerprint,
                                messageId: msg.id,
                                deleteLocalFile: deleteLocalFile,
                              ),
                        );
                      },
                    ),
                  ),
          ),

          // Floating Liquid Glass Composer Bar
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 4, 10, 10),
              child: LinkSendGlassSurface(
                enableBlur: true,
                blurSigma: 20,
                prismRim: true,
                borderRadius: BorderRadius.circular(26),
                boxShadow: [
                  BoxShadow(
                    color: glass.shadowColor,
                    blurRadius: 20,
                    offset: const Offset(0, 6),
                  ),
                  if (isDark)
                    BoxShadow(
                      color: glass.accent.withValues(alpha: 0.12),
                      blurRadius: 18,
                      spreadRadius: -2,
                    ),
                ],
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: '发送图片',
                      icon: const Icon(Icons.image_outlined, size: 21),
                      onPressed: _pickAndSendImages,
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: '发送文件',
                      icon: const Icon(Icons.attach_file_rounded, size: 21),
                      onPressed: _pickAndSendFiles,
                    ),
                    GestureDetector(
                      onLongPress: () => unawaited(_openClipboardHistoryForInput()),
                      child: IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: '粘贴剪贴板（长按查看加密历史）',
                        icon: const Icon(Icons.content_paste_go_rounded, size: 21),
                        onPressed: _handleSmartPaste,
                      ),
                    ),
                    const SizedBox(width: 2),
                    Expanded(
                      child: Focus(
                        onKeyEvent: (node, event) {
                          if (event is KeyDownEvent) {
                            final isCtrlOrMeta = HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed;
                            if (isCtrlOrMeta && event.logicalKey == LogicalKeyboardKey.keyV) {
                              unawaited(_handleSmartPaste());
                              return KeyEventResult.handled;
                            }
                            if (checkPlatformIsDesktop() &&
                                event.logicalKey == LogicalKeyboardKey.enter &&
                                !HardwareKeyboard.instance.isShiftPressed) {
                              unawaited(_sendCurrentText());
                              return KeyEventResult.handled;
                            }
                          }
                          return KeyEventResult.ignored;
                        },
                        child: TextField(
                          controller: _textController,
                          focusNode: _focusNode,
                          minLines: 1,
                          maxLines: 5,
                          textInputAction: checkPlatformIsDesktop() ? TextInputAction.newline : TextInputAction.send,
                          onSubmitted: (_) => _sendCurrentText(),
                          decoration: InputDecoration(
                            hintText: onlineDevice != null
                                ? (checkPlatformIsDesktop() ? '输入文字/链接（Enter 发送，或直接拖入任意内容）' : '输入文字或链接...')
                                : '设备离线（若处于跨网段/VPN，仍可点击右上角「远程」直连）',
                            isDense: true,
                            filled: true,
                            fillColor: theme.brightness == Brightness.dark
                                ? Colors.white.withValues(alpha: 0.06)
                                : Colors.black.withValues(alpha: 0.04),
                            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(20),
                              borderSide: BorderSide(color: glass.borderColor),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(20),
                              borderSide: BorderSide(color: glass.borderColor),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(20),
                              borderSide: BorderSide(color: glass.accent.withValues(alpha: 0.7), width: 1.1),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    TactilePress(
                      enabled: onlineDevice != null,
                      scale: 0.92,
                      child: Tooltip(
                        message: '发送',
                        child: Material(
                          color: Colors.transparent,
                          child: InkWell(
                            customBorder: const CircleBorder(),
                            onTap: onlineDevice != null ? _sendCurrentText : null,
                            child: AnimatedContainer(
                              duration: LinkSendMotion.fast,
                              width: 40,
                              height: 40,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                gradient: onlineDevice != null
                                    ? LinearGradient(
                                        begin: Alignment.topLeft,
                                        end: Alignment.bottomRight,
                                        colors: [glass.accent, glass.accentSecondary],
                                      )
                                    : null,
                                color: onlineDevice != null
                                    ? null
                                    : theme.colorScheme.surfaceContainerHighest,
                                boxShadow: onlineDevice != null
                                    ? [
                                        BoxShadow(
                                          color: glass.accent.withValues(alpha: 0.40),
                                          blurRadius: 10,
                                          offset: const Offset(0, 2),
                                        ),
                                      ]
                                    : null,
                              ),
                              alignment: Alignment.center,
                              child: Icon(
                                Icons.send_rounded,
                                size: 19,
                                color: onlineDevice != null
                                    ? const Color(0xFF042F2E)
                                    : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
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
        ],
      ),
        ],
      ),
    );
  }
}

class ChatConversationPage extends StatelessWidget {
  final String peerFingerprint;

  const ChatConversationPage({
    required this.peerFingerprint,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final glass = LinkSendGlassColors.of(context);
    return Scaffold(
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: const Alignment(0.85, -0.95),
            radius: 1.5,
            colors: [glass.ambientGlow, glass.canvas],
          ),
        ),
        child: SafeArea(
          child: ChatConversationView(
            peerFingerprint: peerFingerprint,
            showBackButton: true,
          ),
        ),
      ),
    );
  }
}
