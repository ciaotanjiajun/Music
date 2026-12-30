package com.rinagi.music

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.provider.Settings
import android.util.Log
import androidx.core.content.FileProvider
import java.io.File
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Android 平台桥：把 Dart 的 music/platform 通道接到原生壳上：
 * - PlaybackMediaService：MediaSession + 通知栏 / 锁屏 / 耳机键 + 音频焦点；
 * - LyricOverlay：TYPE_APPLICATION_OVERLAY 系统悬浮歌词；
 * - 权限：读取本地音频、通知（Android 13+）、悬浮窗「显示在其他应用上层」。
 */
class MainActivity : FlutterActivity() {
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingOverlayResult: MethodChannel.Result? = null
    private var pendingDirectoryResult: MethodChannel.Result? = null
    private var pendingPluginFileResult: MethodChannel.Result? = null
    private var pendingSleepMicResult: MethodChannel.Result? = null
    private var pendingMvResult: MethodChannel.Result? = null
    private var pendingAllFilesResult: MethodChannel.Result? = null
    private var pendingInstallPath: String? = null
    private var channel: MethodChannel? = null

    private val equalizer = SystemEqualizerController()
    private val incomingExecutor: ExecutorService = Executors.newSingleThreadExecutor()
    private val pendingIncomingPaths = ArrayList<String>()
    private val pendingIncomingErrors = ArrayList<String>()
    private var lastHandledIncomingIntent: Intent? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) {
            // 冷启动先清掉上一次残留的 incoming 缓存；与后续复制任务在同一
            // 单线程队列里串行执行，保证先清理再写入本次文件。
            incomingExecutor.execute {
                IncomingAudio.cleanup(applicationContext)
            }
        }
        handleIncomingIntent(intent)
    }

    override fun onNewIntent(incoming: Intent) {
        super.onNewIntent(incoming)
        setIntent(incoming)
        handleIncomingIntent(incoming)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "music/platform")
        channel = ch
        PlatformBridge.channel = ch
        ch.setMethodCallHandler { call, result ->
            try {
                handleCall(call, result)
            } catch (e: Throwable) {
                try {
                    result.error("platform_error", e.message ?: e.toString(), null)
                } catch (_: Throwable) {
                }
            }
        }
        if (pendingIncomingPaths.isNotEmpty() || pendingIncomingErrors.isNotEmpty()) {
            PlatformBridge.sendIncomingReady()
        }
    }

    override fun onDestroy() {
        equalizer.release()
        incomingExecutor.shutdownNow()
        if (PlatformBridge.channel === channel) {
            PlatformBridge.channel = null
        }
        pendingOverlayResult?.success(false)
        pendingOverlayResult = null
        pendingPermissionResult?.success(false)
        pendingPermissionResult = null
        pendingDirectoryResult?.success(null)
        pendingDirectoryResult = null
        pendingPluginFileResult?.success(null)
        pendingPluginFileResult = null
        pendingSleepMicResult?.success(false)
        pendingSleepMicResult = null
        pendingMvResult?.success(false)
        pendingMvResult = null
        pendingAllFilesResult?.success(false)
        pendingAllFilesResult = null
        SleepSoundMonitor.stop()
        pendingInstallPath = null
        super.onDestroy()
    }

    private fun handleCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "requestAudioPermission" -> requestAudioPermission(result)
            "ensureOverlayPermission" -> ensureOverlayPermission(result)
            "pickDirectory" -> pickDirectory(result)
            "openFolder" -> openFolder(call.argument<String>("path") ?: "", result)
            "hasAllFilesAccess" -> result.success(hasAllFilesAccess())
            "requestAllFilesAccess" -> requestAllFilesAccess(result)
            "pickPluginFile" -> pickPluginFile(result)
            "openUrl" -> openUrl(call.argument<String>("url") ?: "", result)
            "openMv" -> {
                val mvArgs = call.arguments as? Map<*, *>
                val mvHeaders = HashMap<String, String>()
                (mvArgs?.get("headers") as? Map<*, *>)?.forEach { (k, v) ->
                    val key = k?.toString()?.trim().orEmpty()
                    val value = v?.toString().orEmpty()
                    if (key.isNotEmpty() && value.isNotEmpty()) mvHeaders[key] = value
                }
                openMv(
                    mvArgs?.get("url") as? String ?: "",
                    mvArgs?.get("title") as? String ?: "",
                    mvHeaders,
                    result
                )
            }
            "shareText" -> shareText(call.argument<String>("text") ?: "", result)
            "installApk" -> installApk(call.argument<String>("path") ?: "", result)

            // ---- 系统均衡器 ----
            "setEqualizer" -> {
                val args = call.arguments as? Map<*, *>
                val sessionId = (args?.get("sessionId") as? Number)?.toInt() ?: 0
                val enabled = args?.get("enabled") as? Boolean ?: false
                val gains = numberList(args?.get("gains"))
                val freqs = numberList(args?.get("frequencies"))
                result.success(equalizer.apply(sessionId, enabled, gains, freqs))
            }
            "releaseEqualizer" -> {
                equalizer.release()
                result.success(null)
            }

            // ---- 系统打开 / 分享音频 ----
            "takeIncomingAudio" -> {
                val out = HashMap<String, Any>()
                out["paths"] = ArrayList(pendingIncomingPaths)
                out["errors"] = ArrayList(pendingIncomingErrors)
                pendingIncomingPaths.clear()
                pendingIncomingErrors.clear()
                result.success(out)
            }

            // ---- 智能关闭：睡眠声音监测 ----
            "sleepMicStart" -> startSleepMic(result)
            "sleepMicStop" -> {
                SleepSoundMonitor.stop()
                PlaybackMediaService.deactivateMicrophone()
                result.success(null)
            }

            // ---- 媒体会话 ----
            "mediaInit" -> {
                PlaybackMediaService.init()
                result.success(true)
            }
            "mediaUpdate" -> {
                val title = call.argument<String>("title") ?: ""
                val artist = call.argument<String>("artist") ?: ""
                val album = call.argument<String>("album") ?: ""
                val duration = call.argument<Number>("durationMs")?.toLong() ?: 0L
                PlaybackMediaService.updateMeta(
                    applicationContext, title, artist, album, duration, ""
                )
                result.success(null)
            }
            "mediaStatus" -> {
                val playing = call.argument<Boolean>("playing") ?: false
                PlaybackMediaService.updateStatus(applicationContext, playing)
                result.success(null)
            }
            "mediaPosition" -> {
                val pos = call.argument<Number>("posMs")?.toLong() ?: 0L
                val dur = call.argument<Number>("durationMs")?.toLong() ?: 0L
                PlaybackMediaService.updatePosition(applicationContext, pos, dur)
                result.success(null)
            }
            "mediaThumb" -> {
                val bytes = call.arguments as? ByteArray
                if (bytes != null && bytes.isNotEmpty()) {
                    PlaybackMediaService.updateThumb(applicationContext, bytes)
                }
                result.success(null)
            }
            "mediaShutdown" -> {
                PlaybackMediaService.shutdown(applicationContext)
                result.success(null)
            }

            // ---- 系统悬浮歌词 ----
            "floatStart" -> {
                val x = call.argument<Number>("x")?.toInt() ?: -1
                val y = call.argument<Number>("y")?.toInt() ?: -1
                val w = call.argument<Number>("w")?.toInt() ?: 860
                val h = call.argument<Number>("h")?.toInt() ?: 120
                val ok = LyricOverlay.show(applicationContext, x, y, w, h)
                result.success(ok)
            }
            "floatUpdate" -> {
                val main = call.argument<String>("main") ?: ""
                val sub = call.argument<String>("sub") ?: ""
                val progress = call.argument<Number>("progress")?.toFloat() ?: 0f
                val wordTiming = call.argument<Boolean>("wordTiming") ?: true
                LyricOverlay.update(main, sub, progress, wordTiming)
                result.success(null)
            }
            "floatSetPos" -> {
                val x = call.argument<Number>("x")?.toInt() ?: -1
                val y = call.argument<Number>("y")?.toInt() ?: -1
                LyricOverlay.setPosition(x, y)
                result.success(null)
            }
            "floatStop" -> {
                LyricOverlay.hide()
                result.success(null)
            }
            "floatConfig" -> {
                LyricOverlay.setConfig(
                    call.argument<Number>("fontSize")?.toInt() ?: 22,
                    call.argument<Number>("opacity")?.toInt() ?: 100,
                    call.argument<Boolean>("showSub") ?: true,
                    call.argument<Number>("style")?.toInt() ?: 1,
                    call.argument<Number>("weight")?.toInt() ?: 2,
                    call.argument<Boolean>("locked") ?: false
                )
                result.success(null)
            }
            "floatColors" -> {
                LyricOverlay.setColors(
                    call.argument<Number>("base")?.toInt() ?: 0xFFFFFFFF.toInt(),
                    call.argument<Number>("hi")?.toInt() ?: 0xFFD0BCFF.toInt(),
                    call.argument<Number>("sub")?.toInt() ?: 0xFFCAC4D0.toInt()
                )
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun numberList(raw: Any?): List<Int> {
        val list = raw as? List<*> ?: return emptyList()
        val out = ArrayList<Int>(list.size)
        for (v in list) {
            if (v is Number) out.add(v.toInt())
        }
        return out
    }

    /** 冷启动 onCreate 与热启动 onNewIntent 共用的入口；同一个 intent 只处理一次。 */
    private fun handleIncomingIntent(incoming: Intent?) {
        if (incoming == null || !IncomingAudio.isIncoming(incoming)) return
        if (incoming === lastHandledIncomingIntent) return
        lastHandledIncomingIntent = incoming
        val snapshot = Intent(incoming)
        incomingExecutor.execute {
            val r = IncomingAudio.process(applicationContext, snapshot)
            runOnUiThread {
                if (!isFinishing && !isDestroyed) {
                    if (r.paths.isNotEmpty()) pendingIncomingPaths.addAll(r.paths)
                    if (r.errors.isNotEmpty()) pendingIncomingErrors.addAll(r.errors)
                    Log.i(
                        "MusicIncoming",
                        "incoming ready paths=${r.paths.size} errors=${r.errors}"
                    )
                    PlatformBridge.sendIncomingReady()
                }
            }
        }
    }

    // ------------------------------------------------------------ 权限

    private fun audioPermission(): String =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            Manifest.permission.READ_MEDIA_AUDIO
        } else {
            Manifest.permission.READ_EXTERNAL_STORAGE
        }

    private fun requestAudioPermission(result: MethodChannel.Result) {
        val audio = audioPermission()
        val audioGranted = checkSelfPermission(audio) == PackageManager.PERMISSION_GRANTED
        val notifNeeded = Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
            PackageManager.PERMISSION_GRANTED
        if (audioGranted) {
            if (notifNeeded) {
                requestPermissions(
                    arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                    REQUEST_NOTIFICATION_PERMISSION
                )
            }
            result.success(true)
            return
        }
        pendingPermissionResult?.success(false)
        pendingPermissionResult = result
        val perms = ArrayList<String>()
        perms.add(audio)
        if (notifNeeded) perms.add(Manifest.permission.POST_NOTIFICATIONS)
        requestPermissions(perms.toTypedArray(), REQUEST_AUDIO_PERMISSION)
    }

    // ------------------------------------------------------------ 智能关闭麦克风

    private fun startSleepMic(result: MethodChannel.Result) {
        val already = checkSelfPermission(Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED
        if (already) {
            result.success(startSleepMicNow())
            return
        }
        pendingSleepMicResult?.success(false)
        pendingSleepMicResult = result
        requestPermissions(
            arrayOf(Manifest.permission.RECORD_AUDIO),
            REQUEST_SLEEP_MIC_PERMISSION
        )
    }

    private fun startSleepMicNow(): Boolean {
        val fg = PlaybackMediaService.activateMicrophone(applicationContext)
        if (!fg) return false
        val ok = SleepSoundMonitor.start(applicationContext)
        if (!ok) PlaybackMediaService.deactivateMicrophone()
        return ok
    }

    private fun ensureOverlayPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M || Settings.canDrawOverlays(this)) {
            result.success(true)
            return
        }
        pendingOverlayResult?.success(false)
        pendingOverlayResult = result
        try {
            val intent = Intent(
                Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                Uri.parse("package:$packageName")
            )
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQUEST_OVERLAY_PERMISSION)
        } catch (_: Throwable) {
            pendingOverlayResult = null
            result.success(false)
        }
    }

    private fun hasAllFilesAccess(): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            return Environment.isExternalStorageManager()
        }
        return checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) ==
            PackageManager.PERMISSION_GRANTED
    }

    private fun requestAllFilesAccess(result: MethodChannel.Result) {
        if (hasAllFilesAccess()) {
            result.success(true)
            return
        }
        pendingAllFilesResult?.success(false)
        pendingAllFilesResult = result
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try {
                val intent = Intent(
                    Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                    Uri.parse("package:$packageName")
                )
                @Suppress("DEPRECATION")
                startActivityForResult(intent, REQUEST_ALL_FILES)
                return
            } catch (_: Throwable) {
            }
            try {
                @Suppress("DEPRECATION")
                startActivityForResult(
                    Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION),
                    REQUEST_ALL_FILES
                )
                return
            } catch (_: Throwable) {
            }
            pendingAllFilesResult = null
            result.success(false)
            return
        }
        requestPermissions(
            arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE),
            REQUEST_ALL_FILES
        )
    }

    /// 在系统文件管理器里定位到指定目录：优先 DocumentsUI 的目录文档 URI，
    /// 失败再用 FileProvider 暴露目录。
    private fun openFolder(path: String, result: MethodChannel.Result) {
        val raw = File(path)
        val dir = if (raw.isFile) (raw.parentFile ?: raw) else raw
        if (!dir.exists()) {
            result.success(false)
            return
        }
        try {
            val abs = dir.absolutePath.replace('\\', '/')
            val primary = Environment.getExternalStorageDirectory()
                .absolutePath.replace('\\', '/').trimEnd('/')
            val docId = when {
                abs == primary -> "primary:"
                abs.startsWith("$primary/") -> "primary:" + abs.removePrefix("$primary/")
                abs.startsWith("/storage/") -> {
                    val rest = abs.removePrefix("/storage/")
                    val slash = rest.indexOf('/')
                    if (slash > 0) {
                        rest.substring(0, slash) + ":" + rest.substring(slash + 1)
                    } else {
                        rest + ":"
                    }
                }
                else -> null
            }
            if (docId != null) {
                val uri = DocumentsContract.buildDocumentUri(
                    "com.android.externalstorage.documents", docId
                )
                val intent = Intent(Intent.ACTION_VIEW).apply {
                    setDataAndType(uri, DocumentsContract.Document.MIME_TYPE_DIR)
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                startActivity(intent)
                result.success(true)
                return
            }
        } catch (_: Throwable) {
        }
        try {
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", dir)
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "resource/folder")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            result.success(true)
        } catch (_: Throwable) {
            result.success(false)
        }
    }

    /// 打开系统文件管理器（SAF）选择音乐目录，并把 tree URI 转回可扫描的本地路径。
    private fun pickDirectory(result: MethodChannel.Result) {
        pendingDirectoryResult?.success(null)
        pendingDirectoryResult = result
        try {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
            }
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQUEST_DIRECTORY)
        } catch (_: Throwable) {
            pendingDirectoryResult = null
            result.success(null)
        }
    }

    /// 打开系统文件管理器（SAF）选择一个 `.js` 插件脚本并读出文本。
    private fun pickPluginFile(result: MethodChannel.Result) {
        pendingPluginFileResult?.success(null)
        pendingPluginFileResult = result
        try {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "*/*"
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQUEST_PLUGIN_FILE)
        } catch (_: Throwable) {
            pendingPluginFileResult = null
            result.success(null)
        }
    }

    private fun treeUriToPath(uri: Uri): String? {
        val docId = try {
            DocumentsContract.getTreeDocumentId(uri)
        } catch (_: Throwable) {
            null
        } ?: return null
        val parts = docId.split(":", limit = 2)
        val volume = parts[0]
        val rel = if (parts.size > 1) parts[1].trim('/') else ""
        val base = if (volume.equals("primary", ignoreCase = true)) {
            Environment.getExternalStorageDirectory().absolutePath
        } else {
            "/storage/$volume"
        }
        return if (rel.isEmpty()) base else "$base/$rel"
    }

    // 用系统浏览器打开 GitHub 仓库 / Release 页面。
    private fun openUrl(url: String, result: MethodChannel.Result) {
        if (url.isBlank()) {
            result.success(false)
            return
        }
        try {
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            result.success(true)
        } catch (_: Throwable) {
            result.success(false)
        }
    }

    // 打开全屏原生 MV 播放页；关闭返回后回调结果，便于 Dart 恢复原歌曲播放。
    // headers 是插件 mv.detail 返回的请求头（Referer / User-Agent 等），原样交给播放器。
    private fun openMv(
        url: String,
        title: String,
        headers: Map<String, String>,
        result: MethodChannel.Result
    ) {
        if (url.isBlank()) {
            result.success(false)
            return
        }
        pendingMvResult?.success(false)
        pendingMvResult = result
        try {
            val intent = Intent(this, MvActivity::class.java).apply {
                putExtra(MvActivity.EXTRA_URL, url)
                putExtra(MvActivity.EXTRA_TITLE, title)
                if (headers.isNotEmpty()) {
                    putStringArrayListExtra(
                        MvActivity.EXTRA_HEADER_KEYS,
                        ArrayList(headers.keys)
                    )
                    putStringArrayListExtra(
                        MvActivity.EXTRA_HEADER_VALUES,
                        ArrayList(headers.values)
                    )
                }
            }
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQUEST_MV_PLAYER)
        } catch (_: Throwable) {
            pendingMvResult = null
            result.success(false)
        }
    }

    // 调起系统分享面板（评论长按菜单的「分享」）。
    private fun shareText(text: String, result: MethodChannel.Result) {
        if (text.isBlank()) {
            result.success(false)
            return
        }
        try {
            val intent = Intent(Intent.ACTION_SEND).apply {
                type = "text/plain"
                putExtra(Intent.EXTRA_TEXT, text)
            }
            startActivity(Intent.createChooser(intent, "分享评论"))
            result.success(true)
        } catch (_: Throwable) {
            result.success(false)
        }
    }

    // 调起系统 APK 安装器；Android 8+ 未授权「安装未知应用」时先跳授权页，
    // 用户允许返回后由 onResume/onActivityResult 自动继续安装。
    private fun installApk(path: String, result: MethodChannel.Result) {
        val file = File(path)
        if (!file.exists()) {
            result.success("missing")
            return
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            !packageManager.canRequestPackageInstalls()
        ) {
            pendingInstallPath = path
            try {
                val intent = Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:$packageName")
                )
                @Suppress("DEPRECATION")
                startActivityForResult(intent, REQUEST_INSTALL_PERMISSION)
                result.success("permission")
            } catch (_: Throwable) {
                pendingInstallPath = null
                result.success("failed")
            }
            return
        }
        result.success(launchApkInstaller(path))
    }

    private fun launchApkInstaller(path: String): String {
        val file = File(path)
        if (!file.exists()) return "missing"
        return try {
            val uri = FileProvider.getUriForFile(
                this, "$packageName.fileprovider", file
            )
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            "started"
        } catch (_: Throwable) {
            "failed"
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQUEST_AUDIO_PERMISSION) {
            val result = pendingPermissionResult
            if (result != null) {
                pendingPermissionResult = null
                val idx = permissions.indexOf(audioPermission())
                val granted = idx >= 0 && grantResults.getOrNull(idx) ==
                    PackageManager.PERMISSION_GRANTED
                result.success(granted)
            }
        } else if (requestCode == REQUEST_SLEEP_MIC_PERMISSION) {
            val result = pendingSleepMicResult
            pendingSleepMicResult = null
            val granted = checkSelfPermission(Manifest.permission.RECORD_AUDIO) ==
                PackageManager.PERMISSION_GRANTED
            if (result != null) {
                result.success(if (granted) startSleepMicNow() else false)
            }
        } else if (requestCode == REQUEST_ALL_FILES) {
            val result = pendingAllFilesResult
            pendingAllFilesResult = null
            result?.success(hasAllFilesAccess())
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQUEST_OVERLAY_PERMISSION) {
            val result = pendingOverlayResult
            if (result != null) {
                pendingOverlayResult = null
                result.success(Settings.canDrawOverlays(this))
            }
        } else if (requestCode == REQUEST_DIRECTORY) {
            val result = pendingDirectoryResult
            if (result != null) {
                pendingDirectoryResult = null
                val uri = data?.data
                if (resultCode == Activity.RESULT_OK && uri != null) {
                    try {
                        contentResolver.takePersistableUriPermission(
                            uri, Intent.FLAG_GRANT_READ_URI_PERMISSION
                        )
                    } catch (_: Throwable) {
                    }
                    result.success(treeUriToPath(uri))
                } else {
                    result.success(null)
                }
            }
        } else if (requestCode == REQUEST_PLUGIN_FILE) {
            val result = pendingPluginFileResult
            if (result != null) {
                pendingPluginFileResult = null
                val uri = data?.data
                if (resultCode != Activity.RESULT_OK || uri == null) {
                    result.success(null)
                } else {
                    try {
                        var name = "plugin.js"
                        try {
                            contentResolver.query(
                                uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null
                            )?.use { c ->
                                if (c.moveToFirst()) {
                                    val idx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                                    if (idx >= 0) {
                                        val n = c.getString(idx)
                                        if (!n.isNullOrBlank()) name = n
                                    }
                                }
                            }
                        } catch (_: Throwable) {
                        }
                        val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() }
                        if (bytes == null || bytes.isEmpty() || bytes.size > 2 * 1024 * 1024) {
                            result.success(null)
                        } else {
                            val map = HashMap<String, Any>()
                            map["name"] = name
                            map["content"] = String(bytes, Charsets.UTF_8)
                            result.success(map)
                        }
                    } catch (_: Throwable) {
                        result.success(null)
                    }
                }
            }
        } else if (requestCode == REQUEST_INSTALL_PERMISSION) {
            val path = pendingInstallPath
            pendingInstallPath = null
            if (path != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                packageManager.canRequestPackageInstalls()
            ) {
                launchApkInstaller(path)
            }
        } else if (requestCode == REQUEST_MV_PLAYER) {
            val result = pendingMvResult
            pendingMvResult = null
            result?.success(true)
        } else if (requestCode == REQUEST_ALL_FILES) {
            val result = pendingAllFilesResult
            pendingAllFilesResult = null
            result?.success(hasAllFilesAccess())
        }
    }

    override fun onResume() {
        super.onResume()
        val result = pendingOverlayResult
        if (result != null) {
            pendingOverlayResult = null
            result.success(Settings.canDrawOverlays(this))
        }
        val apk = pendingInstallPath
        if (apk != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            packageManager.canRequestPackageInstalls()
        ) {
            pendingInstallPath = null
            launchApkInstaller(apk)
        }
    }

    companion object {
        private const val REQUEST_AUDIO_PERMISSION = 9001
        private const val REQUEST_NOTIFICATION_PERMISSION = 9002
        private const val REQUEST_OVERLAY_PERMISSION = 9003
        private const val REQUEST_DIRECTORY = 9004
        private const val REQUEST_INSTALL_PERMISSION = 9005
        private const val REQUEST_PLUGIN_FILE = 9006
        private const val REQUEST_SLEEP_MIC_PERMISSION = 9007
        private const val REQUEST_MV_PLAYER = 9008
        private const val REQUEST_ALL_FILES = 9009
    }
}