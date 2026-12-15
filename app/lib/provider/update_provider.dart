import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/provider/version_provider.dart';
import 'package:localsend_app/util/changelog.dart';
import 'package:localsend_app/util/native/exit_helper.dart';
import 'package:logging/logging.dart';
import 'package:open_file/open_file.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

final _logger = Logger('AppUpdateService');

const kLinkSendGithubRepo = 'duyezhou/LinkSend';
const kLinkSendLatestReleaseApi = 'https://api.github.com/repos/$kLinkSendGithubRepo/releases/latest';
const kLinkSendReleasesPageUrl = 'https://github.com/$kLinkSendGithubRepo/releases';

/// Strips leading `v`/`V` and trailing build/prerelease suffixes for numeric semver comparison.
String normalizeVersionTag(String raw) {
  var v = raw.trim();
  if (v.startsWith('v') || v.startsWith('V')) {
    v = v.substring(1);
  }
  final plusIdx = v.indexOf('+');
  if (plusIdx != -1) {
    v = v.substring(0, plusIdx);
  }
  final dashIdx = v.indexOf('-');
  if (dashIdx != -1) {
    v = v.substring(0, dashIdx);
  }
  return v.trim();
}

/// Returns true when [remoteTag] represents a strictly newer version than [currentVersion].
bool isRemoteVersionNewer(String remoteTag, String currentVersion) {
  final remote = normalizeVersionTag(remoteTag);
  final current = normalizeVersionTag(currentVersion);
  if (remote.isEmpty || current.isEmpty) {
    return false;
  }
  return isNewerVersion(remote, current);
}

class AppUpdateAsset {
  final String name;
  final String downloadUrl;
  final int size;

  const AppUpdateAsset({
    required this.name,
    required this.downloadUrl,
    required this.size,
  });

  factory AppUpdateAsset.fromGithubJson(Map<String, dynamic> json) {
    return AppUpdateAsset(
      name: (json['name'] as String? ?? '').trim(),
      downloadUrl: (json['browser_download_url'] as String? ?? '').trim(),
      size: (json['size'] as num?)?.toInt() ?? 0,
    );
  }
}

class AppUpdateRelease {
  final String version;
  final String tagName;
  final String name;
  final String body;
  final String htmlUrl;
  final DateTime? publishedAt;
  final List<AppUpdateAsset> assets;

  const AppUpdateRelease({
    required this.version,
    required this.tagName,
    required this.name,
    required this.body,
    required this.htmlUrl,
    required this.publishedAt,
    required this.assets,
  });

  factory AppUpdateRelease.fromGithubJson(Map<String, dynamic> json) {
    final tagName = (json['tag_name'] as String? ?? '').trim();
    final rawAssets = (json['assets'] as List<dynamic>? ?? const []);
    final assets = rawAssets
        .whereType<Map<String, dynamic>>()
        .map(AppUpdateAsset.fromGithubJson)
        .where((a) => a.name.isNotEmpty && a.downloadUrl.isNotEmpty)
        .toList();
    return AppUpdateRelease(
      version: normalizeVersionTag(tagName),
      tagName: tagName,
      name: (json['name'] as String? ?? tagName).trim(),
      body: (json['body'] as String? ?? '').trim(),
      htmlUrl: (json['html_url'] as String? ?? kLinkSendReleasesPageUrl).trim(),
      publishedAt: DateTime.tryParse(json['published_at'] as String? ?? ''),
      assets: assets,
    );
  }
}

/// Picks the best release asset for the given platform and Windows install mode.
AppUpdateAsset? selectReleaseAsset(
  List<AppUpdateAsset> assets, {
  required TargetPlatform platform,
  bool isPortableWindows = false,
}) {
  if (assets.isEmpty) return null;

  AppUpdateAsset? firstWhereOrNull(bool Function(AppUpdateAsset a) test) {
    for (final asset in assets) {
      if (test(asset)) return asset;
    }
    return null;
  }

  switch (platform) {
    case TargetPlatform.windows:
      if (isPortableWindows) {
        return firstWhereOrNull((a) {
              final n = a.name.toLowerCase();
              return n.endsWith('.zip') && n.contains('windows') && n.contains('portable');
            }) ??
            firstWhereOrNull((a) {
              final n = a.name.toLowerCase();
              return n.endsWith('.zip') && n.contains('windows');
            }) ??
            firstWhereOrNull((a) => a.name.toLowerCase().endsWith('.exe'));
      }
      return firstWhereOrNull((a) {
            final n = a.name.toLowerCase();
            return n.endsWith('.exe') && n.contains('windows') && n.contains('setup');
          }) ??
          firstWhereOrNull((a) {
            final n = a.name.toLowerCase();
            return n.endsWith('.exe') && n.contains('setup');
          }) ??
          firstWhereOrNull((a) => a.name.toLowerCase().endsWith('.exe'));
    case TargetPlatform.android:
      return firstWhereOrNull((a) {
            final n = a.name.toLowerCase();
            return n.endsWith('.apk') && n.contains('arm64');
          }) ??
          firstWhereOrNull((a) => a.name.toLowerCase().endsWith('.apk'));
    default:
      return null;
  }
}

bool isPortableWindowsMode() {
  if (!Platform.isWindows) return false;
  try {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    return File(p.join(exeDir, 'settings.json')).existsSync();
  } catch (_) {
    return false;
  }
}

enum AppUpdateStatus {
  idle,
  checking,
  upToDate,
  available,
  downloading,
  readyToInstall,
  installing,
  error,
}

class AppUpdateState {
  final bool autoUpdateEnabled;
  final AppUpdateStatus status;
  final String? currentVersion;
  final AppUpdateRelease? release;
  final AppUpdateAsset? selectedAsset;
  final String? downloadedFilePath;
  final int downloadedBytes;
  final int totalBytes;
  final String? errorMessage;

  const AppUpdateState({
    required this.autoUpdateEnabled,
    this.status = AppUpdateStatus.idle,
    this.currentVersion,
    this.release,
    this.selectedAsset,
    this.downloadedFilePath,
    this.downloadedBytes = 0,
    this.totalBytes = 0,
    this.errorMessage,
  });

  double? get downloadProgress {
    if (totalBytes <= 0) return null;
    return (downloadedBytes / totalBytes).clamp(0.0, 1.0);
  }

  AppUpdateState copyWith({
    bool? autoUpdateEnabled,
    AppUpdateStatus? status,
    String? currentVersion,
    AppUpdateRelease? release,
    bool clearRelease = false,
    AppUpdateAsset? selectedAsset,
    bool clearSelectedAsset = false,
    String? downloadedFilePath,
    bool clearDownloadedFilePath = false,
    int? downloadedBytes,
    int? totalBytes,
    String? errorMessage,
    bool clearErrorMessage = false,
  }) {
    return AppUpdateState(
      autoUpdateEnabled: autoUpdateEnabled ?? this.autoUpdateEnabled,
      status: status ?? this.status,
      currentVersion: currentVersion ?? this.currentVersion,
      release: clearRelease ? null : (release ?? this.release),
      selectedAsset: clearSelectedAsset ? null : (selectedAsset ?? this.selectedAsset),
      downloadedFilePath: clearDownloadedFilePath ? null : (downloadedFilePath ?? this.downloadedFilePath),
      downloadedBytes: downloadedBytes ?? this.downloadedBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      errorMessage: clearErrorMessage ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

final appUpdateProvider = NotifierProvider<AppUpdateService, AppUpdateState>((ref) {
  return AppUpdateService(ref.read(persistenceProvider));
}, debugLabel: 'AppUpdateProvider');

class AppUpdateService extends Notifier<AppUpdateState> {
  final PersistenceService _persistence;
  HttpClient? _activeDownloadClient;
  bool _downloadCancelled = false;

  AppUpdateService(this._persistence);

  @override
  AppUpdateState init() {
    return AppUpdateState(
      autoUpdateEnabled: _persistence.getAutoUpdateEnabled(),
    );
  }

  Future<void> setAutoUpdateEnabled(bool enabled) async {
    await _persistence.setAutoUpdateEnabled(enabled);
    state = state.copyWith(autoUpdateEnabled: enabled);
  }

  Future<void> skipRelease(String version) async {
    await _persistence.setSkippedUpdateVersion(version);
    state = state.copyWith(
      status: AppUpdateStatus.idle,
      clearErrorMessage: true,
    );
  }

  Future<AppUpdateRelease?> checkForUpdates({
    bool manual = false,
    bool autoDownload = false,
  }) async {
    if (state.status == AppUpdateStatus.checking ||
        state.status == AppUpdateStatus.downloading ||
        state.status == AppUpdateStatus.installing) {
      return state.release;
    }

    final versionData = await ref.future(versionProvider);
    final currentVersion = normalizeVersionTag(versionData.version);

    state = state.copyWith(
      status: AppUpdateStatus.checking,
      currentVersion: currentVersion,
      clearErrorMessage: true,
    );

    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10)
      ..findProxy = HttpClient.findProxyFromEnvironment;

    try {
      final request = await client
          .getUrl(Uri.parse(kLinkSendLatestReleaseApi))
          .timeout(const Duration(seconds: 12));
      request.headers.set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      request.headers.set(HttpHeaders.userAgentHeader, 'LinkSend/$currentVersion');
      final response = await request.close().timeout(const Duration(seconds: 12));
      final rawBody = await response.transform(utf8.decoder).join().timeout(const Duration(seconds: 12));

      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('GitHub API 返回状态码 ${response.statusCode}');
      }

      final decoded = jsonDecode(rawBody);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('无法解析版本信息');
      }

      final release = AppUpdateRelease.fromGithubJson(decoded);
      if (!isRemoteVersionNewer(release.tagName, currentVersion)) {
        state = state.copyWith(
          status: manual ? AppUpdateStatus.upToDate : AppUpdateStatus.idle,
          clearRelease: true,
          clearSelectedAsset: true,
          clearDownloadedFilePath: true,
          clearErrorMessage: true,
        );
        return null;
      }

      if (!manual && _persistence.getSkippedUpdateVersion() == release.version) {
        state = state.copyWith(
          status: AppUpdateStatus.idle,
          clearErrorMessage: true,
        );
        return null;
      }

      final asset = selectReleaseAsset(
        release.assets,
        platform: defaultTargetPlatform,
        isPortableWindows: isPortableWindowsMode(),
      );

      // Reuse already-downloaded file if present and size matches.
      String? existingPath;
      if (asset != null) {
        final candidate = await _targetFilePath(release.version, asset.name);
        final candidateFile = File(candidate);
        if (await candidateFile.exists()) {
          final existingLen = await candidateFile.length();
          if (existingLen > 0 && (asset.size <= 0 || existingLen == asset.size)) {
            existingPath = candidate;
          }
        }
      }

      if (existingPath != null) {
        state = state.copyWith(
          status: AppUpdateStatus.readyToInstall,
          release: release,
          selectedAsset: asset,
          downloadedFilePath: existingPath,
          downloadedBytes: asset?.size ?? 0,
          totalBytes: asset?.size ?? 0,
          clearErrorMessage: true,
        );
        return release;
      }

      state = state.copyWith(
        status: AppUpdateStatus.available,
        release: release,
        selectedAsset: asset,
        clearDownloadedFilePath: true,
        downloadedBytes: 0,
        totalBytes: asset?.size ?? 0,
        clearErrorMessage: true,
      );

      if (autoDownload && asset != null) {
        await downloadUpdate();
      }

      return release;
    } catch (e, st) {
      _logger.warning('Update check failed: $e', e, st);
      if (manual) {
        state = state.copyWith(
          status: AppUpdateStatus.error,
          errorMessage: '检查更新失败，请检查网络或直接访问 GitHub 发布页。($e)',
        );
      } else {
        state = state.copyWith(
          status: AppUpdateStatus.idle,
          clearErrorMessage: true,
        );
      }
      return null;
    } finally {
      client.close(force: true);
    }
  }

  Future<String?> downloadUpdate() async {
    final release = state.release;
    final asset = state.selectedAsset;
    if (release == null || asset == null) {
      return null;
    }
    if (state.status == AppUpdateStatus.downloading) {
      return null;
    }

    final targetPath = await _targetFilePath(release.version, asset.name);
    final targetFile = File(targetPath);
    if (await targetFile.exists()) {
      final len = await targetFile.length();
      if (len > 0 && (asset.size <= 0 || len == asset.size)) {
        state = state.copyWith(
          status: AppUpdateStatus.readyToInstall,
          downloadedFilePath: targetPath,
          downloadedBytes: len,
          totalBytes: len,
          clearErrorMessage: true,
        );
        return targetPath;
      }
    }

    final partFile = File('$targetPath.part');
    if (await partFile.exists()) {
      try {
        await partFile.delete();
      } catch (_) {}
    }

    _downloadCancelled = false;
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..findProxy = HttpClient.findProxyFromEnvironment;
    _activeDownloadClient = client;

    state = state.copyWith(
      status: AppUpdateStatus.downloading,
      downloadedBytes: 0,
      totalBytes: asset.size,
      clearDownloadedFilePath: true,
      clearErrorMessage: true,
    );

    IOSink? sink;
    try {
      final request = await client
          .getUrl(Uri.parse(asset.downloadUrl))
          .timeout(const Duration(seconds: 20));
      request.followRedirects = true;
      request.maxRedirects = 8;
      request.headers.set(HttpHeaders.userAgentHeader, 'LinkSend/${state.currentVersion ?? 'update'}');

      final response = await request.close().timeout(const Duration(seconds: 30));
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('下载失败，HTTP 状态码 ${response.statusCode}');
      }

      final totalBytes = response.contentLength > 0 ? response.contentLength : asset.size;
      await partFile.parent.create(recursive: true);
      sink = partFile.openWrite();

      var received = 0;
      var lastEmit = DateTime.now();

      await for (final chunk in response) {
        if (_downloadCancelled) {
          throw StateError('cancelled');
        }
        sink.add(chunk);
        received += chunk.length;
        final now = DateTime.now();
        if (now.difference(lastEmit).inMilliseconds >= 150) {
          lastEmit = now;
          state = state.copyWith(
            downloadedBytes: received,
            totalBytes: totalBytes,
          );
        }
      }

      await sink.flush();
      await sink.close();
      sink = null;

      if (received <= 0 || (asset.size > 0 && received != asset.size)) {
        throw StateError('安装包校验失败（已下载 $received 字节，预期 ${asset.size} 字节）');
      }

      if (await targetFile.exists()) {
        await targetFile.delete();
      }
      await partFile.rename(targetPath);

      state = state.copyWith(
        status: AppUpdateStatus.readyToInstall,
        downloadedFilePath: targetPath,
        downloadedBytes: received,
        totalBytes: totalBytes > 0 ? totalBytes : received,
        clearErrorMessage: true,
      );
      return targetPath;
    } catch (e, st) {
      if (sink != null) {
        try {
          await sink.close();
        } catch (_) {}
      }
      if (await partFile.exists()) {
        try {
          await partFile.delete();
        } catch (_) {}
      }

      if (_downloadCancelled) {
        state = state.copyWith(
          status: AppUpdateStatus.available,
          downloadedBytes: 0,
          clearErrorMessage: true,
        );
        return null;
      }

      _logger.warning('Update download failed: $e', e, st);
      state = state.copyWith(
        status: AppUpdateStatus.error,
        errorMessage: '下载更新失败，可重试或在浏览器打开 GitHub 发布页手动下载。($e)',
      );
      return null;
    } finally {
      _activeDownloadClient = null;
      client.close(force: true);
    }
  }

  void cancelDownload() {
    if (state.status != AppUpdateStatus.downloading) return;
    _downloadCancelled = true;
    _activeDownloadClient?.close(force: true);
    _activeDownloadClient = null;
  }

  Future<bool> installDownloadedUpdate() async {
    final filePath = state.downloadedFilePath;
    final release = state.release;
    if (filePath == null || !File(filePath).existsSync()) {
      if (release != null) {
        await openReleasePage(release.htmlUrl);
      }
      return false;
    }

    state = state.copyWith(
      status: AppUpdateStatus.installing,
      clearErrorMessage: true,
    );

    try {
      if (Platform.isWindows) {
        if (filePath.toLowerCase().endsWith('.zip')) {
          await _launchWindowsPortableUpdater(filePath);
        } else {
          await _launchWindowsSetupUpdater(filePath);
        }
        await Future<void>.delayed(const Duration(milliseconds: 250));
        await exitApp();
      }

      if (Platform.isAndroid) {
        await Permission.requestInstallPackages.request();
        final result = await OpenFile.open(
          filePath,
          type: 'application/vnd.android.package-archive',
        );
        if (result.type != ResultType.done) {
          state = state.copyWith(
            status: AppUpdateStatus.error,
            errorMessage: '无法调起系统安装器：${result.message}',
          );
          return false;
        }
        state = state.copyWith(status: AppUpdateStatus.readyToInstall);
        return true;
      }

      if (release != null) {
        await openReleasePage(release.htmlUrl);
      }
      state = state.copyWith(status: AppUpdateStatus.readyToInstall);
      return true;
    } catch (e, st) {
      _logger.warning('Install update failed: $e', e, st);
      state = state.copyWith(
        status: AppUpdateStatus.error,
        errorMessage: '启动安装程序失败：$e',
      );
      return false;
    }
  }

  Future<void> openReleasePage([String? url]) async {
    final target = Uri.parse(url ?? state.release?.htmlUrl ?? kLinkSendReleasesPageUrl);
    await launchUrl(target, mode: LaunchMode.externalApplication);
  }

  Future<String> _targetFilePath(String version, String assetName) async {
    final dir = await getTemporaryDirectory();
    final safeName = assetName.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    return p.join(dir.path, 'linksend_updates', version, safeName);
  }

  Future<void> _launchWindowsSetupUpdater(String installerPath) async {
    final installDir = File(Platform.resolvedExecutable).parent.path;
    final tempDir = await getTemporaryDirectory();
    final scriptPath = p.join(tempDir.path, 'linksend_apply_update.bat');
    final escapedInstaller = installerPath.replaceAll('"', '');
    final escapedDir = installDir.replaceAll('"', '');

    final bat = '''@echo off
timeout /t 1 /nobreak >nul
start /wait "" "$escapedInstaller" /S /D=$escapedDir
timeout /t 1 /nobreak >nul
tasklist /FI "IMAGENAME eq LinkSend.exe" 2>nul | find /I "LinkSend.exe" >nul
if errorlevel 1 (
  start "" "$escapedDir\\LinkSend.exe"
)
del /f /q "$escapedInstaller" >nul 2>&1
del /f /q "%~f0" >nul 2>&1
''';
    await File(scriptPath).writeAsString(bat, flush: true);
    await Process.start(
      'cmd.exe',
      ['/c', scriptPath],
      mode: ProcessStartMode.detached,
    );
  }

  Future<void> _launchWindowsPortableUpdater(String zipPath) async {
    final installDir = File(Platform.resolvedExecutable).parent.path;
    final tempDir = await getTemporaryDirectory();
    final scriptPath = p.join(tempDir.path, 'linksend_apply_portable_update.ps1');
    final currentPid = pid;
    final escapedZip = zipPath.replaceAll("'", "''");
    final escapedDir = installDir.replaceAll("'", "''");
    final escapedStage = p.join(tempDir.path, 'linksend_portable_stage').replaceAll("'", "''");

    final ps1 = '''\$ErrorActionPreference = 'SilentlyContinue'
Wait-Process -Id $currentPid -Timeout 15
Start-Sleep -Milliseconds 500
\$stage = '$escapedStage'
if (Test-Path \$stage) { Remove-Item -Recurse -Force \$stage }
Expand-Archive -Path '$escapedZip' -DestinationPath \$stage -Force
\$src = \$stage
\$subDirs = Get-ChildItem -Path \$stage -Directory
if ((Get-ChildItem -Path \$stage -File).Count -eq 0 -and \$subDirs.Count -eq 1) {
  \$src = \$subDirs[0].FullName
}
Get-ChildItem -Path \$src -Force | ForEach-Object {
  if (\$_.Name -ieq 'settings.json') { return }
  Copy-Item -Path \$_.FullName -Destination '$escapedDir' -Recurse -Force
}
Start-Process -FilePath (Join-Path '$escapedDir' 'LinkSend.exe')
Remove-Item -Recurse -Force \$stage
Remove-Item -Force '$escapedZip'
Remove-Item -Force \$PSCommandPath
''';
    await File(scriptPath).writeAsString(ps1, flush: true);
    await Process.start(
      'powershell.exe',
      [
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-WindowStyle',
        'Hidden',
        '-File',
        scriptPath,
      ],
      mode: ProcessStartMode.detached,
    );
  }
}
