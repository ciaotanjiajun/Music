package com.rinagi.music

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import android.util.Log
import android.webkit.MimeTypeMap
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.util.Locale

/**
 * 系统「用音乐打开」与分享音频的接收器。
 *
 * - ACTION_VIEW / ACTION_SEND / ACTION_SEND_MULTIPLE 解析目标 URI，保持传入顺序；
 * - content:// 在后台线程复制到 cacheDir/incoming/（不写进曲库扫描目录），
 *   file:// 直接返回原路径；
 * - 文件名保留显示名与音频扩展名，清洗非法字符并处理重名；只有缺少扩展名时
 *   才用 ContentResolver.getType 辅助推断；
 * - 失败只记录日志并收集简短提示，不抛异常、不打断其它文件。
 */
object IncomingAudio {
    private const val TAG = "MusicIncoming"

    private val AUDIO_EXTENSIONS = setOf(
        ".mp3", ".flac", ".wav", ".m4a", ".aac", ".ogg", ".oga", ".opus",
        ".wma", ".ncm", ".qmc0", ".qmc2", ".qmc3", ".qmcflac", ".qmcogg",
        ".mflac", ".mflac0", ".mgg", ".mgg0", ".mgg1", ".mggl", ".tkm",
        ".bkcmp3", ".bkcflac", ".666c6163", ".6d7033", ".6f6767", ".6d3461",
        ".776176", ".kwm", ".kgm", ".kgma", ".vpr", ".xm", ".tm0", ".tm2",
        ".tm3", ".tm6"
    )

    private val ILLEGAL_FILE_CHARS = Regex("[\\\\/:*?\"<>|\\u0000-\\u001F\\u007F]")

    /** 同一次运行内已复制过的 content URI -> 本地缓存路径，重复打开复用同一文件。 */
    private val copiedByUri = HashMap<String, String>()

    data class Result(
        val paths: List<String>,
        val errors: List<String>
    )

    fun isIncoming(intent: Intent?): Boolean {
        val action = intent?.action ?: return false
        return action == Intent.ACTION_VIEW ||
            action == Intent.ACTION_SEND ||
            action == Intent.ACTION_SEND_MULTIPLE
    }

    /** 冷启动清理上一次残留的 incoming 缓存。 */
    fun cleanup(context: Context) {
        synchronized(copiedByUri) { copiedByUri.clear() }
        val dir = File(context.cacheDir, "incoming")
        if (!dir.exists()) return
        try {
            dir.listFiles()?.forEach { child ->
                try {
                    child.deleteRecursively()
                } catch (_: Throwable) {
                }
            }
            Log.i(TAG, "old incoming cache cleaned")
        } catch (e: Throwable) {
            Log.w(TAG, "incoming cache cleanup failed", e)
        }
    }

    /** 在后台线程调用：解析并缓存 intent 里的全部音频，返回可播放本地路径与失败提示。 */
    fun process(context: Context, intent: Intent): Result {
        val errors = ArrayList<String>()
        val out = ArrayList<String>()
        val uris = extractUris(intent, errors)
        if (uris.isEmpty()) {
            if (errors.isEmpty()) errors.add("没有收到可打开的音频文件")
            Log.w(TAG, "incoming empty: action=${intent.action} errors=$errors")
            return Result(emptyList(), errors.distinct())
        }
        val incomingDir = File(context.cacheDir, "incoming")
        try {
            incomingDir.mkdirs()
        } catch (e: Throwable) {
            Log.w(TAG, "mkdir incoming failed", e)
        }
        for (uri in uris) {
            try {
                when (uri.scheme?.lowercase(Locale.ROOT)) {
                    "file" -> handleFileUri(uri, out, errors)
                    "content" -> {
                        val copied = copyContentUri(context, uri, incomingDir, errors)
                        if (copied != null) out.add(copied)
                    }
                    else -> {
                        Log.w(TAG, "unsupported scheme uri=$uri")
                        errors.add("不支持的文件来源")
                    }
                }
            } catch (e: Throwable) {
                Log.w(TAG, "incoming uri failed: $uri", e)
                errors.add("无法读取所选音频")
            }
        }
        Log.i(TAG, "incoming processed paths=$out errors=$errors")
        return Result(out, errors.distinct())
    }

    private fun handleFileUri(uri: Uri, out: MutableList<String>, errors: MutableList<String>) {
        val path = uri.path
        if (path.isNullOrBlank()) {
            errors.add("音频文件不存在或无法访问")
            return
        }
        val file = File(path)
        if (!file.exists() || !file.isFile) {
            Log.w(TAG, "file uri missing: $path")
            errors.add("音频文件不存在或无法访问")
            return
        }
        if (!isAudioFileName(file.name)) {
            Log.w(TAG, "file uri not audio: $path")
            errors.add("不是支持的音频格式")
            return
        }
        out.add(file.absolutePath)
        Log.i(TAG, "incoming file -> ${file.absolutePath}")
    }

    private fun extractUris(intent: Intent, errors: MutableList<String>): List<Uri> {
        val out = ArrayList<Uri>()
        val seen = HashSet<String>()
        fun add(uri: Uri?) {
            if (uri == null) return
            val scheme = uri.scheme?.lowercase(Locale.ROOT)
            if (scheme != "content" && scheme != "file") {
                Log.w(TAG, "ignore unsupported uri: $uri")
                errors.add("不支持的文件来源")
                return
            }
            if (seen.add(uri.toString())) out.add(uri)
        }

        when (intent.action) {
            Intent.ACTION_VIEW -> {
                val data = intent.data
                if (data != null) {
                    add(data)
                } else {
                    val clip = intent.clipData
                    if (clip != null) {
                        for (i in 0 until clip.itemCount) add(clip.getItemAt(i)?.uri)
                    }
                }
            }
            Intent.ACTION_SEND -> {
                add(streamExtra(intent))
                val clip = intent.clipData
                if (clip != null) {
                    for (i in 0 until clip.itemCount) add(clip.getItemAt(i)?.uri)
                }
            }
            Intent.ACTION_SEND_MULTIPLE -> {
                for (u in streamListExtra(intent)) add(u)
                val clip = intent.clipData
                if (clip != null) {
                    for (i in 0 until clip.itemCount) add(clip.getItemAt(i)?.uri)
                }
            }
        }
        return out
    }

    private fun streamExtra(intent: Intent): Uri? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val typed = intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
            if (typed != null) return typed
        } else {
            @Suppress("DEPRECATION")
            val legacy = intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
            if (legacy != null) return legacy
        }
        return intent.extras?.get(Intent.EXTRA_STREAM) as? Uri
    }

    private fun streamListExtra(intent: Intent): List<Uri> {
        val out = ArrayList<Uri>()
        var list: List<Uri>? = null
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            list = intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            @Suppress("DEPRECATION")
            list = intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)
        }
        if (list != null && list.isNotEmpty()) {
            out.addAll(list)
            return out
        }
        val raw = intent.extras?.get(Intent.EXTRA_STREAM)
        if (raw is List<*>) {
            for (item in raw) {
                if (item is Uri) out.add(item)
            }
        }
        if (out.isEmpty()) {
            val single = streamExtra(intent)
            if (single != null) out.add(single)
        }
        return out
    }

    private fun copyContentUri(
        context: Context,
        uri: Uri,
        dir: File,
        errors: MutableList<String>
    ): String? {
        val uriKey = uri.toString()
        synchronized(copiedByUri) {
            val existing = copiedByUri[uriKey]
            if (existing != null) {
                val f = File(existing)
                if (f.isFile && f.length() > 0L) {
                    Log.i(TAG, "incoming content reused: $uri -> $existing")
                    return existing
                }
                copiedByUri.remove(uriKey)
            }
        }
        if (!dir.exists() && !dir.mkdirs()) {
            Log.w(TAG, "cannot create incoming dir: ${dir.absolutePath}")
            errors.add("无法保存所选音频")
            return null
        }
        val displayName = queryDisplayName(context, uri)
        val resolvedName = resolveAudioName(context, uri, displayName, errors) ?: return null
        val dot = resolvedName.lastIndexOf('.')
        if (dot <= 0 || dot >= resolvedName.length - 1) {
            errors.add("不是支持的音频格式")
            return null
        }
        val ext = resolvedName.substring(dot)
        val base = sanitizeBase(resolvedName.substring(0, dot))
        val target = uniqueTarget(dir, base, ext)
        val tmp = File(dir, ".${target.name}.${System.nanoTime()}.part")
        try {
            val input = context.contentResolver.openInputStream(uri)
                ?: throw IOException("openInputStream returned null")
            input.use { ins ->
                FileOutputStream(tmp).use { outs ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        val n = ins.read(buf)
                        if (n < 0) break
                        if (n > 0) outs.write(buf, 0, n)
                    }
                    outs.flush()
                }
            }
            if (!tmp.exists() || tmp.length() <= 0L) {
                throw IOException("copied file is empty")
            }
            if (!tmp.renameTo(target)) {
                tmp.copyTo(target, overwrite = false)
                tmp.delete()
            }
            Log.i(
                TAG,
                "incoming content copied: $uri -> ${target.absolutePath} (${target.length()} bytes)"
            )
            synchronized(copiedByUri) {
                copiedByUri[uriKey] = target.absolutePath
            }
            return target.absolutePath
        } catch (e: Throwable) {
            Log.w(TAG, "incoming content copy failed: $uri", e)
            try {
                if (tmp.exists()) tmp.delete()
            } catch (_: Throwable) {
            }
            try {
                if (target.exists()) target.delete()
            } catch (_: Throwable) {
            }
            errors.add("无法读取所选音频")
            return null
        }
    }

    private fun queryDisplayName(context: Context, uri: Uri): String? {
        try {
            context.contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME),
                null,
                null,
                null
            )?.use { c ->
                if (c.moveToFirst()) {
                    val idx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (idx >= 0) {
                        val name = c.getString(idx)
                        if (!name.isNullOrBlank()) return name
                    }
                }
            }
        } catch (e: Throwable) {
            Log.w(TAG, "query display name failed: $uri", e)
        }
        return null
    }

    private fun resolveAudioName(
        context: Context,
        uri: Uri,
        displayName: String?,
        errors: MutableList<String>
    ): String? {
        val decodedSegment = try {
            uri.lastPathSegment?.let { Uri.decode(it) }
        } catch (_: Throwable) {
            null
        }
        val raw = (displayName?.trim()?.takeIf { it.isNotEmpty() } ?: decodedSegment ?: "").trim()
        val leaf = raw.substringAfterLast('/').substringAfterLast('\\')
        val dot = leaf.lastIndexOf('.')
        val hasExtension = dot > 0 && dot < leaf.length - 1
        if (hasExtension) {
            val ext = leaf.substring(dot).lowercase(Locale.ROOT)
            if (ext in AUDIO_EXTENSIONS) return leaf
            Log.w(TAG, "reject non-audio extension: $leaf")
            errors.add("不是支持的音频格式")
            return null
        }
        // 只有缺少扩展名时才用 ContentResolver.getType 辅助判断。
        val mime = try {
            context.contentResolver.getType(uri)?.lowercase(Locale.ROOT)
        } catch (e: Throwable) {
            Log.w(TAG, "getType failed: $uri", e)
            null
        }
        val ext = extensionForAudioMime(mime)
        if (ext == null) {
            Log.w(TAG, "reject audio without extension: name=$leaf mime=$mime")
            errors.add("不是支持的音频格式")
            return null
        }
        val base = leaf.trim().trimEnd('.').ifBlank { "incoming_audio" }
        return base + ext
    }

    private fun extensionForAudioMime(mime: String?): String? {
        val m = mime?.trim()?.lowercase(Locale.ROOT) ?: return null
        if (m != "application/ogg" && !m.startsWith("audio/")) return null
        val direct = when (m) {
            "audio/mpeg", "audio/mp3", "audio/x-mpeg", "audio/mpeg3", "audio/x-mpeg-3" -> ".mp3"
            "audio/flac", "audio/x-flac" -> ".flac"
            "audio/mp4", "audio/x-m4a", "audio/m4a", "audio/x-mp4" -> ".m4a"
            "audio/ogg", "application/ogg", "audio/vorbis", "audio/x-ogg" -> ".ogg"
            "audio/opus" -> ".opus"
            "audio/oga" -> ".oga"
            "audio/wav", "audio/x-wav", "audio/wave" -> ".wav"
            "audio/aac", "audio/aacp", "audio/x-aac" -> ".aac"
            "audio/x-ms-wma", "audio/wma" -> ".wma"
            else -> null
        }
        if (direct != null) return direct
        val guessed = try {
            MimeTypeMap.getSingleton().getExtensionFromMimeType(m)?.lowercase(Locale.ROOT)
        } catch (_: Throwable) {
            null
        }
        if (guessed != null) {
            val ext = ".$guessed"
            if (ext in AUDIO_EXTENSIONS) return ext
        }
        return null
    }

    private fun isAudioFileName(name: String): Boolean {
        val dot = name.lastIndexOf('.')
        if (dot < 0 || dot >= name.length - 1) return false
        return name.substring(dot).lowercase(Locale.ROOT) in AUDIO_EXTENSIONS
    }

    private fun sanitizeBase(raw: String): String {
        var s = ILLEGAL_FILE_CHARS.replace(raw, "_").trim().trim('.').trim()
        if (s.isEmpty() || s == "." || s == "..") s = "incoming_audio"
        if (s.length > 80) s = s.take(80).trimEnd('.', ' ').trim()
        if (s.isEmpty()) s = "incoming_audio"
        return s
    }

    private fun uniqueTarget(dir: File, base: String, ext: String): File {
        var candidate = File(dir, "$base$ext")
        var n = 1
        while (candidate.exists()) {
            candidate = File(dir, "${base}_$n$ext")
            n++
        }
        return candidate
    }
}
