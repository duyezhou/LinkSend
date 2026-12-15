import 'dart:async';

const kQuickShareTargetToken = '__QUICK_SHARE__';
const kQuickShareShelfToken = '__quick_share__';

enum DesktopSendActionType {
  picker,
  peer,
  quickShare,
}

class DesktopSendRequest {
  final String targetFingerprint;
  final List<String> paths;

  const DesktopSendRequest({
    required this.targetFingerprint,
    required this.paths,
  });

  DesktopSendActionType get actionType {
    final normalized = targetFingerprint.trim();
    if (normalized.isEmpty) {
      return DesktopSendActionType.picker;
    }
    if (normalized.toUpperCase() == kQuickShareTargetToken) {
      return DesktopSendActionType.quickShare;
    }
    return DesktopSendActionType.peer;
  }

  bool get isEmpty => paths.isEmpty;
}

String _stripOuterQuotes(String raw) {
  var s = raw.trim();
  if (s.length >= 2 &&
      ((s.startsWith('"') && s.endsWith('"')) || (s.startsWith("'") && s.endsWith("'")))) {
    s = s.substring(1, s.length - 1).trim();
  }
  return s;
}

List<String> deduplicateDesktopPaths(Iterable<String> rawPaths) {
  final seen = <String>{};
  final result = <String>[];
  for (final raw in rawPaths) {
    final cleaned = _stripOuterQuotes(raw);
    if (cleaned.isEmpty) continue;
    final key = cleaned.toLowerCase();
    if (seen.add(key)) {
      result.add(cleaned);
    }
  }
  return result;
}

/// Parses `--target <fp>` and `--send <path>` CLI arguments (supports cold start
/// and unit tests, including Chinese characters and spaces in paths).
DesktopSendRequest? parseDesktopSendArgs(List<String> args) {
  var target = '';
  final rawPaths = <String>[];

  for (var i = 0; i < args.length; i++) {
    final token = args[i].trim();
    if (token == '--target' && i + 1 < args.length) {
      target = _stripOuterQuotes(args[++i]);
    } else if (token.startsWith('--target=')) {
      target = _stripOuterQuotes(token.substring('--target='.length));
    } else if (token == '--send' && i + 1 < args.length) {
      rawPaths.add(args[++i]);
    } else if (token.startsWith('--send=')) {
      rawPaths.add(token.substring('--send='.length));
    }
  }

  final deduped = deduplicateDesktopPaths(rawPaths);
  if (deduped.isEmpty) return null;
  return DesktopSendRequest(targetFingerprint: target, paths: deduped);
}

/// Parses the named-pipe wire payload format: `targetFp\tpath1\npath2\n...`
DesktopSendRequest? parseDesktopIpcWireMessage(String message) {
  final tabIdx = message.indexOf('\t');
  final target = tabIdx >= 0 ? message.substring(0, tabIdx).trim() : '';
  final body = tabIdx >= 0 ? message.substring(tabIdx + 1) : message;
  final lines = body.split(RegExp(r'[\r\n]+'));
  final deduped = deduplicateDesktopPaths(lines);
  if (deduped.isEmpty) return null;
  return DesktopSendRequest(targetFingerprint: target, paths: deduped);
}

/// Debounces bursts of concurrent Explorer context-menu launches (200ms window)
/// into a single deduplicated [DesktopSendRequest].
class DesktopSendBatchAggregator {
  final Duration debounceWindow;
  final void Function(DesktopSendRequest batch) onBatchReady;

  Timer? _timer;
  String _pendingTarget = '';
  final List<String> _pendingPaths = [];
  final Set<String> _seenKeys = {};

  DesktopSendBatchAggregator({
    required this.onBatchReady,
    this.debounceWindow = const Duration(milliseconds: 200),
  });

  void addRequest(DesktopSendRequest request) {
    if (request.paths.isEmpty) return;
    if (request.targetFingerprint.trim().isNotEmpty) {
      _pendingTarget = request.targetFingerprint.trim();
    }
    for (final path in request.paths) {
      final cleaned = _stripOuterQuotes(path);
      if (cleaned.isEmpty) continue;
      if (_seenKeys.add(cleaned.toLowerCase())) {
        _pendingPaths.add(cleaned);
      }
    }
    _timer?.cancel();
    _timer = Timer(debounceWindow, flushNow);
  }

  void addCliArgs(List<String> args) {
    final parsed = parseDesktopSendArgs(args);
    if (parsed != null) {
      addRequest(parsed);
    }
  }

  void addWireMessage(String message) {
    final parsed = parseDesktopIpcWireMessage(message);
    if (parsed != null) {
      addRequest(parsed);
    }
  }

  void flushNow() {
    _timer?.cancel();
    _timer = null;
    if (_pendingPaths.isEmpty) return;
    final batch = DesktopSendRequest(
      targetFingerprint: _pendingTarget,
      paths: List<String>.unmodifiable(_pendingPaths),
    );
    _pendingTarget = '';
    _pendingPaths.clear();
    _seenKeys.clear();
    onBatchReady(batch);
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
    _pendingTarget = '';
    _pendingPaths.clear();
    _seenKeys.clear();
  }
}
