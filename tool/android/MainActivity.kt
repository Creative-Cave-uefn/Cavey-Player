package app.cavey.cave_player

import android.app.Activity
import android.content.Intent
import android.provider.OpenableColumns
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import android.os.Environment
import dev.ffmpegkit_maintained.ytdlp.YtDlp
import dev.ffmpegkit_maintained.ytdlp.YtDlpRequest
import java.util.concurrent.Executors
import java.util.Locale

// Нужен AudioServiceActivity: плеер в уведомлении работает с тем же движком Flutter.
// Установка обновлений: Dart скачивает APK в cache/updates, а системный установщик
// открывается здесь. Подпись должна совпадать с установленной — поэтому ключ в CI один и тот же.
class MainActivity : AudioServiceActivity() {
    // Вход через браузер: Google возвращает код по ссылке com.googleusercontent.apps.…:/oauth2redirect
    private var authChannel: MethodChannel? = null

    private fun forwardAuth(intent: Intent?) {
        val data = intent?.data ?: return
        if (data.scheme?.startsWith("com.googleusercontent.apps.") == true) {
            authChannel?.invokeMethod("redirect", data.toString())
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        forwardAuth(intent)
        handleShare(intent, fresh = true)
        handleWidget(intent, fresh = true)
    }

    // ── выбор файлов, «Поделиться» и виджеты ──
    private var filesChannel: MethodChannel? = null
    private var shareChannel: MethodChannel? = null
    private var widgetChannel: MethodChannel? = null
    private var pickResult: MethodChannel.Result? = null
    private val ioExecutor = Executors.newSingleThreadExecutor()
    private var pendingShareText: String? = null
    private var pendingShareFiles: List<String>? = null
    private var pendingWidgetAction: String? = null
    private val pickCode = 4711

    private fun displayName(uri: Uri): String {
        var name: String? = null
        try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) name = c.getString(0)
            }
        } catch (_: Exception) {}
        val raw = name ?: uri.lastPathSegment ?: "track"
        return raw.replace(Regex("[\\\\/:*?\"<>|]"), "_").take(150)
    }

    /// Файл из другого приложения копируется во временную папку: загрузчик работает с обычными путями
    private fun copyIn(uris: List<Uri>): List<String> {
        val dir = File(cacheDir, "incoming/${System.currentTimeMillis()}")
        dir.mkdirs()
        val out = ArrayList<String>()
        for (uri in uris) {
            try {
                val f = File(dir, displayName(uri))
                contentResolver.openInputStream(uri)?.use { input -> f.outputStream().use { input.copyTo(it) } }
                if (f.length() > 0) out.add(f.absolutePath)
            } catch (_: Exception) {}
        }
        return out
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != pickCode) return
        val result = pickResult ?: return
        pickResult = null
        if (resultCode != Activity.RESULT_OK || data == null) {
            result.success(emptyList<String>())
            return
        }
        val uris = ArrayList<Uri>()
        val clip = data.clipData
        if (clip != null) {
            for (i in 0 until clip.itemCount) clip.getItemAt(i).uri?.let { uris.add(it) }
        } else {
            data.data?.let { uris.add(it) }
        }
        ioExecutor.execute {
            val paths = copyIn(uris)
            runOnUiThread { result.success(paths) }
        }
    }

    @Suppress("DEPRECATION")
    private fun handleShare(intent: Intent?, fresh: Boolean) {
        if (intent == null) return
        val action = intent.action ?: return
        if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE) return
        val type = intent.type ?: ""
        if (type.startsWith("text/")) {
            val text = intent.getStringExtra(Intent.EXTRA_TEXT) ?: return
            if (fresh && shareChannel != null) shareChannel?.invokeMethod("text", text) else pendingShareText = text
            return
        }
        val uris = ArrayList<Uri>()
        if (action == Intent.ACTION_SEND) {
            (intent.getParcelableExtra<android.os.Parcelable>(Intent.EXTRA_STREAM) as? Uri)?.let { uris.add(it) }
        } else {
            intent.getParcelableArrayListExtra<android.os.Parcelable>(Intent.EXTRA_STREAM)?.forEach { p -> (p as? Uri)?.let { uris.add(it) } }
        }
        if (uris.isEmpty()) return
        // Повторно тот же Intent не разбираем (поворот экрана)
        intent.action = null
        ioExecutor.execute {
            val paths = copyIn(uris)
            runOnUiThread {
                if (paths.isEmpty()) return@runOnUiThread
                if (fresh && shareChannel != null) shareChannel?.invokeMethod("files", paths) else pendingShareFiles = paths
            }
        }
    }

    private fun handleWidget(intent: Intent?, fresh: Boolean) {
        val a = intent?.getStringExtra("cavey_action") ?: return
        intent.removeExtra("cavey_action")
        if (fresh && widgetChannel != null) widgetChannel?.invokeMethod("action", a) else pendingWidgetAction = a
    }

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        handleShare(intent, fresh = false)
        handleWidget(intent, fresh = false)
        // Android 13+: без разрешения уведомление с кнопками плеера не покажется
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) !=
            android.content.pm.PackageManager.PERMISSION_GRANTED
        ) {
            requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 7)
        }
    }

    private val youtubeExecutor = Executors.newSingleThreadExecutor()
    @Volatile private var youtubeBusy = false

    private fun validYoutubeUrl(url: String): Boolean {
        val uri = Uri.parse(url)
        if (uri.scheme != "https" || uri.userInfo != null) return false
        val host = uri.host?.lowercase(Locale.ROOT) ?: return false
        if (host == "youtu.be" || host == "www.youtu.be") return uri.pathSegments.isNotEmpty()
        if (host !in setOf("youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com")) return false
        if (uri.path == "/watch") return !uri.getQueryParameter("v").isNullOrEmpty()
        val segments = uri.pathSegments
        return segments.size >= 2 && segments[0] in setOf("shorts", "live") && segments[1].isNotEmpty()
    }

    private fun startYoutubeDownload(url: String, channel: MethodChannel, result: MethodChannel.Result) {
        if (!validYoutubeUrl(url)) {
            result.error("invalid_url", "Нужна HTTPS-ссылка на одно видео YouTube", null)
            return
        }
        if (youtubeBusy) {
            result.error("busy", "Другая загрузка уже выполняется", null)
            return
        }
        youtubeBusy = true
        youtubeExecutor.execute {
            try {
                YtDlp.init(applicationContext)
                val music = File(getExternalFilesDir(Environment.DIRECTORY_MUSIC) ?: filesDir, "YouTube")
                check(music.exists() || music.mkdirs()) { "Не удалось открыть папку Music/YouTube" }
                // Keep song names clean: isolate each download in its own directory.
                val taskDir = File(music, "download_${System.currentTimeMillis()}")
                check(taskDir.mkdirs()) { "Не удалось создать папку загрузки" }
                val template = File(taskDir, "%(title).100B.%(ext)s").absolutePath
                val request = YtDlpRequest(url).setOutputTemplate(template)
                    .addOption("--no-playlist")
                    .addOption("--no-mtime")
                    .addOption("--max-filesize", "250M")
                    // The app's Drive library already recognizes M4A.
                    // Do not mislabel WebM/Opus bytes as M4A.
                    .addOption("-f", "bestaudio[ext=m4a]/best[ext=m4a]")
                val response = YtDlp.execute(request) { percent, _, line ->
                    runOnUiThread {
                        channel.invokeMethod("progress", mapOf(
                            "percent" to percent.toDouble(),
                            "message" to if (line.length > 180) line.take(180) else line
                        ))
                    }
                }
                check(response.isSuccess) { "yt-dlp завершился с кодом ${response.exitCode}" }
                val file = taskDir.listFiles()
                    ?.filter { it.isFile && it.extension.lowercase(Locale.ROOT) == "m4a" && it.length() > 0L }
                    ?.maxByOrNull { it.lastModified() }
                    ?: throw IllegalStateException("Загрузчик не создал M4A файл")
                runOnUiThread {
                    result.success(mapOf("path" to file.absolutePath, "size" to file.length()))
                }
            } catch (error: Exception) {
                runOnUiThread {
                    result.error("download_failed", error.message ?: "Не удалось скачать аудио", null)
                }
            } finally {
                youtubeBusy = false
            }
        }
    }

    @Suppress("DEPRECATION")
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        authChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "cavey/auth")
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        filesChannel = MethodChannel(messenger, "cavey/files").also { ch ->
            ch.setMethodCallHandler { call, result ->
                when (call.method) {
                    "pickAudio" -> {
                        pickResult?.success(emptyList<String>())
                        pickResult = result
                        val i = Intent(Intent.ACTION_OPEN_DOCUMENT)
                            .addCategory(Intent.CATEGORY_OPENABLE)
                            .setType("audio/*")
                            .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                        try {
                            startActivityForResult(i, pickCode)
                        } catch (e: Exception) {
                            pickResult = null
                            result.error("pick", e.toString(), null)
                        }
                    }
                    "pickImage" -> {
                        // Картинка или GIF для аватара и баннера: одна, копия во временной папке
                        pickResult?.success(emptyList<String>())
                        pickResult = result
                        val i = Intent(Intent.ACTION_OPEN_DOCUMENT)
                            .addCategory(Intent.CATEGORY_OPENABLE)
                            .setType("image/*")
                        try {
                            startActivityForResult(i, pickCode)
                        } catch (e: Exception) {
                            pickResult = null
                            result.error("pick", e.toString(), null)
                        }
                    }
                    "cleanup" -> {
                        ioExecutor.execute { File(cacheDir, "incoming").deleteRecursively() }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
        shareChannel = MethodChannel(messenger, "cavey/share").also { ch ->
            ch.setMethodCallHandler { call, result ->
                when (call.method) {
                    "initial" -> {
                        val m = HashMap<String, Any?>()
                        m["text"] = pendingShareText
                        m["files"] = pendingShareFiles
                        pendingShareText = null
                        pendingShareFiles = null
                        result.success(m)
                    }
                    else -> result.notImplemented()
                }
            }
        }
        widgetChannel = MethodChannel(messenger, "cavey/widget").also { ch ->
            ch.setMethodCallHandler { call, result ->
                when (call.method) {
                    "update" -> {
                        CaveyWidgetData.save(
                            applicationContext,
                            call.argument<String>("title") ?: "",
                            call.argument<String>("artist") ?: "",
                            call.argument<Boolean>("playing") ?: false,
                            call.argument<String>("cover"),
                            call.argument<Int>("progress") ?: 0,
                            call.argument<String>("pos") ?: ""
                        )
                        CaveyWidgetData.refreshAll(applicationContext)
                        result.success(null)
                    }
                    "initialAction" -> {
                        val a = pendingWidgetAction
                        pendingWidgetAction = null
                        result.success(a)
                    }
                    else -> result.notImplemented()
                }
            }
        }
        val youtubeChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "cavey/youtube")
        youtubeChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "download" -> startYoutubeDownload(
                    call.argument<String>("url") ?: "", youtubeChannel, result
                )
                else -> result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "cavey/installer")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "canInstall" -> result.success(
                        Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
                            packageManager.canRequestPackageInstalls()
                    )
                    "openSettings" -> {
                        val intent = Intent(
                            Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                            Uri.parse("package:$packageName")
                        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(intent)
                        result.success(null)
                    }
                    "install" -> {
                        val path = call.argument<String>("path")
                        if (path == null) {
                            result.error("args", "path is null", null)
                        } else {
                            try {
                                val uri = FileProvider.getUriForFile(
                                    this, "$packageName.fileprovider", File(path)
                                )
                                val intent = Intent(Intent.ACTION_VIEW)
                                    .setDataAndType(uri, "application/vnd.android.package-archive")
                                    .addFlags(
                                        Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                            Intent.FLAG_ACTIVITY_NEW_TASK
                                    )
                                startActivity(intent)
                                result.success(true)
                            } catch (e: Exception) {
                                result.error("install", e.toString(), null)
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }
}
