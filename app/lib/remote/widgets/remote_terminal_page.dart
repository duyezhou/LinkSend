import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:localsend_app/remote/remote_client.dart';

class RemoteTerminalPage extends StatefulWidget {
  final RemoteClientSession session;

  const RemoteTerminalPage({
    required this.session,
    super.key,
  });

  @override
  State<RemoteTerminalPage> createState() => _RemoteTerminalPageState();
}

class _RemoteTerminalPageState extends State<RemoteTerminalPage> {
  final StringBuffer _buffer = StringBuffer();
  final TextEditingController _inputController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final List<String> _history = [];
  int _historyCursor = -1;
  StreamSubscription<String>? _sub;

  @override
  void initState() {
    super.initState();
    _sub = widget.session.terminalOutput.listen((chunk) {
      setState(() {
        _buffer.write(chunk);
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scrollController.hasClients) {
          _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
        }
      });
    });
    widget.session.startTerminal();
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel() ?? Future.value());
    widget.session.killTerminal();
    _inputController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _submitCommand() {
    final cmd = _inputController.text;
    if (cmd.trim().isNotEmpty) {
      _history.add(cmd);
      _historyCursor = _history.length;
    }
    _buffer.writeln('> $cmd');
    widget.session.writeTerminal('$cmd\n');
    _inputController.clear();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final isWinPeer = widget.session.peerPlatform == 'windows';
    return Scaffold(
      backgroundColor: const Color(0xFF0C0C0C),
      appBar: AppBar(
        backgroundColor: const Color(0xFF1F2937),
        foregroundColor: Colors.white,
        title: Text('${widget.session.peerAlias} · 远程终端'),
        actions: [
          IconButton(
            tooltip: '复制全部终端输出',
            icon: const Icon(Icons.copy_all_rounded),
            onPressed: () {
              unawaited(Clipboard.setData(ClipboardData(text: _buffer.toString())));
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已复制终端输出')));
            },
          ),
          IconButton(
            tooltip: '清屏',
            icon: const Icon(Icons.cleaning_services_outlined),
            onPressed: () => setState(_buffer.clear),
          ),
          IconButton(
            tooltip: '重启远程 Shell',
            icon: const Icon(Icons.restart_alt_rounded),
            onPressed: () {
              _buffer.writeln('\n--- 正在重启远程终端会话 ---');
              widget.session.startTerminal();
              setState(() {});
            },
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Container(
              color: const Color(0xFF111827),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _QuickTermChip(
                      label: 'Ctrl+C',
                      onTap: () => widget.session.writeTerminal('\x03'),
                    ),
                    _QuickTermChip(
                      label: isWinPeer ? 'ipconfig' : 'ip addr',
                      onTap: () => widget.session.writeTerminal(isWinPeer ? 'ipconfig\n' : 'ip addr\n'),
                    ),
                    _QuickTermChip(
                      label: isWinPeer ? 'dir' : 'ls -la',
                      onTap: () => widget.session.writeTerminal(isWinPeer ? 'dir\n' : 'ls -la\n'),
                    ),
                    _QuickTermChip(
                      label: 'whoami',
                      onTap: () => widget.session.writeTerminal('whoami\n'),
                    ),
                    if (_history.isNotEmpty) ...[
                      _QuickTermChip(
                        label: '↑ 上一条',
                        onTap: () {
                          if (_history.isEmpty) return;
                          _historyCursor = (_historyCursor - 1).clamp(0, _history.length - 1);
                          _inputController.text = _history[_historyCursor];
                        },
                      ),
                    ],
                  ],
                ),
              ),
            ),
            Expanded(
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                child: SingleChildScrollView(
                  controller: _scrollController,
                  child: SelectableText(
                    _buffer.toString(),
                    style: const TextStyle(
                      fontFamily: 'Consolas',
                      color: Color(0xFF34D399),
                      fontSize: 13.5,
                      height: 1.38,
                    ),
                  ),
                ),
              ),
            ),
            Container(
              color: const Color(0xFF1F2937),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  const Text(
                    '\$ ',
                    style: TextStyle(color: Colors.lightBlueAccent, fontWeight: FontWeight.bold, fontSize: 16),
                  ),
                  Expanded(
                    child: TextField(
                      controller: _inputController,
                      autofocus: true,
                      style: const TextStyle(color: Colors.white, fontFamily: 'Consolas', fontSize: 14),
                      decoration: const InputDecoration(
                        hintText: '输入远程命令，按回车执行...',
                        hintStyle: TextStyle(color: Colors.white38),
                        border: InputBorder.none,
                        isDense: true,
                      ),
                      onSubmitted: (_) => _submitCommand(),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.send_rounded, color: Colors.lightBlueAccent),
                    onPressed: _submitCommand,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _QuickTermChip extends StatelessWidget {
  final String label;
  final VoidCallback onTap;

  const _QuickTermChip({required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: OutlinedButton(
        style: OutlinedButton.styleFrom(
          foregroundColor: Colors.white70,
          side: const BorderSide(color: Colors.white24),
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 10),
        ),
        onPressed: onTap,
        child: Text(label, style: const TextStyle(fontSize: 12)),
      ),
    );
  }
}
