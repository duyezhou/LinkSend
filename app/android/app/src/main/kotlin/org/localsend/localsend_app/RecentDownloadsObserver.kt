package org.localsend.localsend_app

import android.os.Build
import android.os.Environment
import android.os.FileObserver
import android.os.Handler
import android.os.Looper
import java.io.File
import java.util.Locale

/**
 * Fast scanner and on-demand inotify FileObserver for common Android download
 * folders (WeChat, DingTalk, QQ, Feishu/Lark, Download, Documents).
 */
class RecentDownloadsObserver(
    private val onChanged: () -> Unit,
) {
    companion object {
        private const val DEBOUNCE_MS = 300L
        private const val MAX_DEPTH = 2
        private const val WATCH_MASK = FileObserver.CLOSE_WRITE or FileObserver.MOVED_TO
        private val IGNORED_EXTENSIONS = setOf(
            "tmp",
            "temp",
            "crdownload",
            "part",
            "downloading",
            "bak",
        )
    }

    private data class MonitoredRoot(
        val dir: File,
        val source: String,
        val sourceLabel: String,
        val maxDepth: Int,
    )

    private val mainHandler = Handler(Looper.getMainLooper())
    private val observers = mutableListOf<FileObserver>()
    @Volatile
    private var watching = false

    private val notifyRunnable = Runnable {
        if (watching) {
            onChanged()
        }
    }

    private fun buildMonitoredRoots(): List<MonitoredRoot> {
        @Suppress("DEPRECATION")
        val ext = Environment.getExternalStorageDirectory() ?: return emptyList()
        // Specific app subdirectories come first so classification prefers them over generic Download.
        return listOf(
            MonitoredRoot(File(ext, "Download/WeiXin"), "wechat", "微信", MAX_DEPTH),
            MonitoredRoot(File(ext, "Download/DingTalk"), "dingtalk", "钉钉", MAX_DEPTH),
            MonitoredRoot(File(ext, "DingTalk"), "dingtalk", "钉钉", MAX_DEPTH),
            MonitoredRoot(File(ext, "Download/QQfile_recv"), "qq", "QQ", MAX_DEPTH),
            MonitoredRoot(File(ext, "Download/Feishu"), "feishu", "飞书", MAX_DEPTH),
            MonitoredRoot(File(ext, "Download/Lark"), "feishu", "飞书", MAX_DEPTH),
            MonitoredRoot(File(ext, "Download"), "download", "下载", MAX_DEPTH),
            MonitoredRoot(File(ext, "Documents"), "documents", "文档", MAX_DEPTH),
        )
    }

    fun scanRecentFiles(maxAgeDays: Int = 7, limit: Int = 50): List<Map<String, Any>> {
        val now = System.currentTimeMillis()
        val minModifiedMs = if (maxAgeDays > 0) now - maxAgeDays * 86_400_000L else 0L
        val safeLimit = limit.coerceIn(1, 200)
        val seenPaths = HashSet<String>()
        val results = mutableListOf<Pair<Long, Map<String, Any>>>()

        for (root in buildMonitoredRoots()) {
            if (!root.dir.exists() || !root.dir.isDirectory) continue
            collectFiles(
                dir = root.dir,
                root = root,
                depth = 0,
                minModifiedMs = minModifiedMs,
                seenPaths = seenPaths,
                out = results,
            )
        }

        results.sortByDescending { it.first }
        return results.take(safeLimit).map { it.second }
    }

    private fun collectFiles(
        dir: File,
        root: MonitoredRoot,
        depth: Int,
        minModifiedMs: Long,
        seenPaths: MutableSet<String>,
        out: MutableList<Pair<Long, Map<String, Any>>>,
    ) {
        val children = runCatching { dir.listFiles() }.getOrNull() ?: return
        for (child in children) {
            val name = child.name
            if (name.startsWith(".")) continue
            if (child.isDirectory) {
                if (depth < root.maxDepth) {
                    collectFiles(child, root, depth + 1, minModifiedMs, seenPaths, out)
                }
                continue
            }
            if (!child.isFile) continue
            if (isIgnoredTempFile(name)) continue
            val size = runCatching { child.length() }.getOrDefault(0L)
            if (size <= 0L) continue
            val modifiedMs = runCatching { child.lastModified() }.getOrDefault(0L)
            if (modifiedMs <= 0L || modifiedMs < minModifiedMs) continue
            val canonical = runCatching { child.canonicalPath }.getOrDefault(child.absolutePath)
            if (!seenPaths.add(canonical)) continue

            val ext = name.substringAfterLast('.', "").lowercase(Locale.US)
            val sourceInfo = classifySource(canonical, root)
            out.add(
                modifiedMs to mapOf(
                    "path" to child.absolutePath,
                    "name" to name,
                    "size" to size,
                    "modifiedMs" to modifiedMs,
                    "source" to sourceInfo.first,
                    "sourceLabel" to sourceInfo.second,
                    "extension" to ext,
                )
            )
        }
    }

    private fun classifySource(path: String, fallback: MonitoredRoot): Pair<String, String> {
        val norm = path.replace('\\', '/').lowercase(Locale.US)
        return when {
            norm.contains("/download/weixin/") || norm.contains("/tencent/micromsg/download/") -> "wechat" to "微信"
            norm.contains("/download/dingtalk/") || norm.contains("/dingtalk/") -> "dingtalk" to "钉钉"
            norm.contains("/download/qqfile_recv/") -> "qq" to "QQ"
            norm.contains("/download/feishu/") || norm.contains("/download/lark/") -> "feishu" to "飞书"
            norm.contains("/documents/") -> "documents" to "文档"
            else -> fallback.source to fallback.sourceLabel
        }
    }

    private fun isIgnoredTempFile(name: String): Boolean {
        val trimmed = name.trim()
        if (trimmed.isEmpty() || trimmed.startsWith(".")) return true
        val ext = trimmed.substringAfterLast('.', "").lowercase(Locale.US)
        if (ext.isNotEmpty() && ext in IGNORED_EXTENSIONS) return true
        return false
    }

    fun startWatching() {
        stopWatching()
        watching = true
        val watchedDirs = HashSet<String>()
        for (root in buildMonitoredRoots()) {
            if (!root.dir.exists() || !root.dir.isDirectory) continue
            val canonical = runCatching { root.dir.canonicalPath }.getOrDefault(root.dir.absolutePath)
            if (!watchedDirs.add(canonical)) continue
            registerObserverForDir(root.dir)
            // Also watch immediate subdirectories (depth 1) so newly saved app folders trigger live refreshes.
            val subdirs = runCatching { root.dir.listFiles { f -> f.isDirectory && !f.name.startsWith(".") } }.getOrNull()
            if (subdirs != null) {
                for (sub in subdirs.take(24)) {
                    val subCanonical = runCatching { sub.canonicalPath }.getOrDefault(sub.absolutePath)
                    if (watchedDirs.add(subCanonical)) {
                        registerObserverForDir(sub)
                    }
                }
            }
        }
    }

    private fun registerObserverForDir(dir: File) {
        val observer = createObserver(dir)
        if (observer != null) {
            runCatching {
                observer.startWatching()
                observers.add(observer)
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun createObserver(dir: File): FileObserver? {
        return runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                object : FileObserver(dir, WATCH_MASK) {
                    override fun onEvent(event: Int, path: String?) {
                        if (path != null && !isIgnoredTempFile(path)) {
                            scheduleNotify()
                        }
                    }
                }
            } else {
                object : FileObserver(dir.absolutePath, WATCH_MASK) {
                    override fun onEvent(event: Int, path: String?) {
                        if (path != null && !isIgnoredTempFile(path)) {
                            scheduleNotify()
                        }
                    }
                }
            }
        }.getOrNull()
    }

    private fun scheduleNotify() {
        if (!watching) return
        mainHandler.removeCallbacks(notifyRunnable)
        mainHandler.postDelayed(notifyRunnable, DEBOUNCE_MS)
    }

    fun stopWatching() {
        watching = false
        mainHandler.removeCallbacks(notifyRunnable)
        for (obs in observers) {
            runCatching { obs.stopWatching() }
        }
        observers.clear()
    }

    fun release() {
        stopWatching()
    }
}
