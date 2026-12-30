package app.cavey.cave_player

import android.app.Activity
import android.content.Intent
import android.provider.OpenableColumns
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.android.TransparencyMode
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import android.os.Environment
import dev.ffmpegkit_maintained.ytdlp.YtDlp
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

    /** Системное окно выбора наушников и колонок; на старых Android — настройки Bluetooth */
    private fun showOutputs(): Boolean {
        if (Build.VERSION.SDK_INT >= 34) {
            try {
                if (android.media.MediaRouter2.getInstance(this).showSystemOutputSwitcher()) return true
            } catch (_: Exception) {}
        }
        return try {
            startActivity(Intent(Settings.ACTION_BLUETOOTH_SETTINGS))
            true
        } catch (_: Exception) { false }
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
        if (action == Intent.ACTION_VIEW && intent.data?.scheme == "caveplayer") {
            val text = intent.data.toString()
            intent.action = null
            if (fresh && shareChannel != null) shareChannel?.invokeMethod("text", text) else pendingShareText = text
            return
        }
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

    // Экран 120 Гц: плееру хватает 60 — анимации интерфейса идут на 60 кадрах, а батарея и нагрев
    // заметно меньше. В покое Flutter кадров не рисует вовсе (кроме медленного фона)
    private fun capRefreshRate() {
        if (Build.VERSION.SDK_INT < 23) return
        try {
            val d = if (Build.VERSION.SDK_INT >= 30) display else @Suppress("DEPRECATION") windowManager.defaultDisplay
            d ?: return
            val now = d.mode
            val mode = d.supportedModes
                .filter { it.physicalWidth == now.physicalWidth && it.physicalHeight == now.physicalHeight }
                .filter { it.refreshRate >= 59f }
                .minByOrNull { it.refreshRate } ?: return
            val attrs = window.attributes
            attrs.preferredDisplayModeId = mode.modeId
            attrs.preferredRefreshRate = mode.refreshRate
            window.attributes = attrs
        } catch (_: Exception) {}
    }

    private val ambient by lazy { CaveyAmbient(this) }

    // Flutter рисует на прозрачной поверхности поверх окна, под ней виден нативный фон
    override fun getTransparencyMode(): TransparencyMode = TransparencyMode.transparent

    override fun onStart() {
        super.onStart()
        ambient.setShown(true)
    }

    override fun onStop() {
        ambient.setShown(false)
        super.onStop()
    }

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        handleShare(intent, fresh = false)
        handleWidget(intent, fresh = false)
        capRefreshRate()
        // Живой фон — под прозрачным Flutter (см. CaveyAmbient)
        val root = findViewById<android.widget.FrameLayout>(android.R.id.content)
        root.addView(ambient, 0, android.widget.FrameLayout.LayoutParams(-1, -1))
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
    @Volatile private var youtubeCancelled = false

    private fun validYoutubeUrl(url: String): Boolean {
        val uri = Uri.parse(url)
        if (uri.scheme != "https" || uri.userInfo != null || (uri.port != -1 && uri.port != 443)) return false
        val host = uri.host?.lowercase(Locale.ROOT) ?: return false
        if (host == "youtu.be" || host == "www.youtu.be") return uri.pathSegments.isNotEmpty()
        if (host !in setOf("youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com")) return false
        if (uri.path == "/watch") return !uri.getQueryParameter("v").isNullOrEmpty()
        val segments = uri.pathSegments
        return segments.size >= 2 && segments[0] in setOf("shorts", "live") && segments[1].isNotEmpty()
    }

    /// Версия yt-dlp, вшитая в библиотеку, быстро устаревает: YouTube меняет защиту каждые несколько недель,
    /// а библиотека обновляется редко и сама обновлять yt-dlp не умеет. Поэтому приложение скачивает
    /// официальную сборку yt-dlp с GitHub (проверяя контрольную сумму из того же релиза) и подключает
    /// её во встроенный Python вместо вшитой
    private val ytDlpDir get() = File(filesDir, "yt-dlp")
    private val ytDlpZip get() = File(ytDlpDir, "yt-dlp.zip")
    @Volatile private var ytDlpActive: Long = 0L // lastModified подключённой сборки

    private fun fetchText(url: String, limit: Int): ByteArray {
        val c = java.net.URL(url).openConnection() as java.net.HttpURLConnection
        c.connectTimeout = 20000
        c.readTimeout = 60000
        c.instanceFollowRedirects = true
        try {
            check(c.responseCode == 200) { "GitHub ответил ${c.responseCode}" }
            val out = java.io.ByteArrayOutputStream()
            c.inputStream.use { input ->
                val buf = ByteArray(64 * 1024)
                while (true) {
                    val n = input.read(buf)
                    if (n < 0) break
                    out.write(buf, 0, n)
                    check(out.size() <= limit) { "Слишком большой ответ" }
                }
            }
            return out.toByteArray()
        } finally {
            c.disconnect()
        }
    }

    /// Качает свежий yt-dlp, если своей копии нет, она старше [maxAgeMs] или [force]. true — копия обновилась
    private fun refreshYtDlp(maxAgeMs: Long, force: Boolean): Boolean {
        val zip = ytDlpZip
        if (!force && zip.exists() && System.currentTimeMillis() - zip.lastModified() < maxAgeMs) return false
        val base = "https://github.com/yt-dlp/yt-dlp/releases/latest/download/"
        val sums = String(fetchText(base + "SHA2-256SUMS", 64 * 1024))
        val want = sums.lineSequence().map { it.trim().split(Regex("\\s+")) }
            .firstOrNull { it.size == 2 && it[1] == "yt-dlp" }?.get(0)?.lowercase(Locale.ROOT)
            ?: throw IllegalStateException("В релизе yt-dlp нет контрольной суммы")
        if (zip.exists() && sha256(zip.readBytes()) == want) {
            zip.setLastModified(System.currentTimeMillis()) // та же версия: просто отмечаем проверку
            return false
        }
        val bytes = fetchText(base + "yt-dlp", 64 * 1024 * 1024)
        check(sha256(bytes) == want) { "Контрольная сумма yt-dlp не сошлась" }
        ytDlpDir.mkdirs()
        val tmp = File(ytDlpDir, "yt-dlp.zip.part")
        tmp.writeBytes(bytes)
        check(tmp.renameTo(zip) || (zip.delete() && tmp.renameTo(zip))) { "Не удалось сохранить yt-dlp" }
        android.util.Log.i("CaveyYoutube", "скачан свежий yt-dlp, ${bytes.size} байт")
        return true
    }

    /// Обработчик прогресса для yt-dlp: Python вызывает его методы напрямую
    class YtProgress(private val cb: (Double, String) -> Unit) {
        fun onProgress(percent: Double, line: String) = cb(percent, line)
    }

    /// Запуск yt-dlp своей обёрткой: библиотечная передаёт ему только часть параметров (например, не
    /// умеет --js-runtimes). Аргументы — как в командной строке; ошибка yt-dlp приходит исключением
    private fun runYtDlp(args: List<String>, progress: (Double, String) -> Unit) {
        val py = com.chaquo.python.Python.getInstance()
        val scope = py.getBuiltins().callAttr("dict")
        py.getBuiltins().callAttr("exec", YT_RUNNER, scope)
        val code = scope.callAttr("get", "run").call(args.toTypedArray(), YtProgress(progress)).toInt()
        check(code == 0) { "yt-dlp завершился с кодом $code" }
    }

    private fun sha256(b: ByteArray) = java.security.MessageDigest.getInstance("SHA-256").digest(b)
        .joinToString("") { "%02x".format(it) }

    /// Подключает скачанный yt-dlp во встроенный Python: ставит его первым в sys.path и выгружает уже
    /// загруженные модули yt_dlp и обёртку библиотеки, чтобы следующий запуск импортировал их заново
    private fun activateYtDlp() {
        val zip = ytDlpZip
        if (!zip.exists() || zip.lastModified() == ytDlpActive) return
        val py = com.chaquo.python.Python.getInstance()
        val sys = py.getModule("sys")
        val path = sys["path"]!!
        val p = zip.absolutePath
        while (path.callAttr("__contains__", p).toBoolean()) path.callAttr("remove", p)
        path.callAttr("insert", 0, p)
        py.getModule("importlib").callAttr("invalidate_caches")
        val modules = sys["modules"]!!
        val names = py.getBuiltins().callAttr("list", modules.callAttr("keys")).asList()
        for (n in names) {
            val name = n.toString()
            if (name == "yt_dlp" || name.startsWith("yt_dlp.") || name == "ytdlp_runner") modules.callAttr("pop", name, null)
        }
        // В zip-сборке есть и сам yt_dlp, и его zipimport-путь: проверяем, что подхватилась именно она
        val version = py.getModule("yt_dlp.version")["__version__"].toString()
        ytDlpActive = zip.lastModified()
        android.util.Log.i("CaveyYoutube", "yt-dlp $version")
    }

    private fun resolveYoutube(input: String, playlist: Boolean, result: MethodChannel.Result) {
        val uri = Uri.parse(input)
        val valid = if (playlist) {
            uri.scheme == "https" && uri.userInfo == null && (uri.port == -1 || uri.port == 443) &&
            uri.host?.lowercase(Locale.ROOT) in setOf("youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com") &&
            uri.path == "/playlist" && (uri.getQueryParameter("list") ?: "").matches(Regex("[A-Za-z0-9_-]{1,150}"))
        } else validYoutubeUrl(input) || (input.isNotBlank() && input.length <= 200 && uri.scheme == null && !input.contains("://"))
        if (!valid) { result.error("invalid_query", "Неверная ссылка или запрос", null); return }
        if (youtubeBusy) { result.error("busy", "Другая загрузка уже выполняется", null); return }
        youtubeBusy = true
        youtubeExecutor.execute {
            try {
                YtDlp.init(applicationContext)
                try { refreshYtDlp(24L * 3600 * 1000, false) } catch (_: Exception) {}
                activateYtDlp()
                val py = com.chaquo.python.Python.getInstance()
                val scope = py.getBuiltins().callAttr("dict")
                py.getBuiltins().callAttr("exec", YT_RUNNER, scope)
                val qjs = File(applicationInfo.nativeLibraryDir, "libqjs.so")
                val json = scope.callAttr("get", "resolve").call(input, playlist, if (qjs.canExecute()) qjs.absolutePath else "").toString()
                val arr = org.json.JSONArray(json)
                val rows = (0 until arr.length()).map { i ->
                    val row = arr.getJSONObject(i)
                    mapOf("id" to row.getString("id"), "title" to row.optString("title"),
                        "channel" to row.optString("channel"), "seconds" to row.optInt("seconds"))
                }
                youtubeBusy = false
                runOnUiThread { result.success(rows) }
            } catch (e: Exception) {
                youtubeBusy = false
                runOnUiThread { result.error("resolve_failed", e.message ?: "Не удалось получить список YouTube", null) }
            } catch (e: LinkageError) {
                youtubeBusy = false
                runOnUiThread { result.error("runtime_linkage", e.javaClass.simpleName, null) }
            }
        }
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
        youtubeCancelled = false
        youtubeExecutor.execute {
            var taskDir: File? = null
            try {
                YtDlp.init(applicationContext)
                val music = File(getExternalFilesDir(Environment.DIRECTORY_MUSIC) ?: filesDir, "YouTube")
                check(music.exists() || music.mkdirs()) { "Не удалось открыть папку Music/YouTube" }
                // Keep song names clean: isolate each download in its own directory.
                val dir = File(music, "download_${System.currentTimeMillis()}")
                check(dir.mkdirs()) { "Не удалось создать папку загрузки" }
                taskDir = dir
                val template = File(dir, "%(title).100B.%(ext)s").absolutePath
                fun progress(percent: Double, message: String) = runOnUiThread {
                    channel.invokeMethod("progress", mapOf(
                        "percent" to percent,
                        "message" to if (message.length > 180) message.take(180) else message
                    ))
                }
                // Свежий yt-dlp раз в сутки; не вышло (нет сети до GitHub) — работаем с тем, что есть
                try { refreshYtDlp(24L * 3600 * 1000, false) } catch (e: Exception) {
                    android.util.Log.w("CaveyYoutube", "yt-dlp не обновился: ${e.message}")
                }
                activateYtDlp()
                // YouTube отказал (HTTP 403) — значит, yt-dlp опять устарел: проверяем новый релиз и пробуем ещё раз
                var retried = false
                while (true) {
                    val args = mutableListOf(
                        "--no-playlist", "--no-mtime", "--max-filesize", "250M", "--newline",
                        // The app's Drive library already recognizes M4A.
                        // Do not mislabel WebM/Opus bytes as M4A.
                        "-f", "bestaudio[ext=m4a]/best[ext=m4a]",
                        "-o", template,
                    )
                    // JS-движок для задач YouTube (без него — 403): QuickJS лежит среди нативных библиотек
                    val qjs = File(applicationInfo.nativeLibraryDir, "libqjs.so")
                    if (qjs.canExecute()) args += listOf("--js-runtimes", "quickjs:${qjs.absolutePath}")
                    else android.util.Log.w("CaveyYoutube", "QuickJS нет в сборке — YouTube может отказать")
                    args += url
                    try {
                        check(!youtubeCancelled) { "Отменено" }
                        runYtDlp(args) { percent, line ->
                            check(!youtubeCancelled) { "Отменено" }
                            progress(percent, line)
                        }
                        check(!youtubeCancelled) { "Отменено" }
                        break
                    } catch (error: Exception) {
                        val refused = (error.message ?: "").let { it.contains("403") || it.contains("Forbidden") }
                        if (youtubeCancelled || !refused || retried) throw error
                        retried = true
                        progress(0.0, "YouTube отказал — проверяю обновление загрузчика…")
                        val updated = try { refreshYtDlp(0, true) } catch (e: Exception) {
                            android.util.Log.w("CaveyYoutube", "yt-dlp не обновился: ${e.message}")
                            false
                        }
                        if (!updated) throw error
                        activateYtDlp()
                        dir.listFiles()?.forEach { it.delete() }
                        progress(0.0, "Пробую ещё раз…")
                    }
                }
                val file = dir.listFiles()
                    ?.filter { it.isFile && it.extension.lowercase(Locale.ROOT) == "m4a" && it.length() > 0L }
                    ?.maxByOrNull { it.lastModified() }
                    ?: throw IllegalStateException("Загрузчик не создал M4A файл")
                youtubeBusy = false
                runOnUiThread {
                    result.success(mapOf("path" to file.absolutePath, "size" to file.length()))
                }
            } catch (error: Exception) {
                taskDir?.deleteRecursively() // недокачанное не оставляем
                val cancelled = youtubeCancelled
                youtubeBusy = false
                runOnUiThread {
                    result.error(if (cancelled) "download_cancelled" else "download_failed", error.message ?: "Не удалось скачать аудио", null)
                }
            } catch (error: LinkageError) {
                taskDir?.deleteRecursively()
                youtubeBusy = false
                runOnUiThread { result.error("runtime_linkage", error.javaClass.simpleName, null) }
            }
        }
    }

    @Suppress("DEPRECATION")
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        authChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "cavey/auth")
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        CaveyNet.attach(MethodChannel(messenger, "cavey/net"))
        CaveyAudio.attach(this, messenger)
        MethodChannel(messenger, "cavey/downloads").setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    CaveyDownloadService.start(applicationContext, call.argument<String>("text") ?: "Скачивание…")
                    result.success(null)
                }
                "stop" -> {
                    CaveyDownloadService.stop(applicationContext)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(messenger, "cavey/output").setMethodCallHandler { call, result ->
            when (call.method) {
                "model" -> result.success(
                    Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME)?.takeIf { it.isNotBlank() } ?: Build.MODEL)
                "show" -> result.success(showOutputs())
                else -> result.notImplemented()
            }
        }
        MethodChannel(messenger, "cavey/ambient").setMethodCallHandler { call, result ->
            when (call.method) {
                "show" -> {
                    @Suppress("UNCHECKED_CAST")
                    result.success(ambient.show(call.argument<String>("key"), call.argument<List<ByteArray>>("images")))
                }
                "playing" -> {
                    ambient.setPlaying(call.arguments as? Boolean ?: false)
                    result.success(true)
                }
                "status" -> result.success(ambient.status())
                "ping" -> result.success(true)
                else -> result.notImplemented()
            }
        }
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
        // Use the same serialized worker as the existing Python runtime.
        // Never start diagnostics while a download or metadata lookup is running.
        MethodChannel(messenger, "cavey/runtime_diagnostics").setMethodCallHandler { call, result ->
            if (call.method != "run" && call.method != "runBackground") {
                result.notImplemented()
            } else if (youtubeBusy) {
                result.error("busy", "Python runtime is busy", null)
            } else {
                youtubeBusy = true
                youtubeExecutor.execute {
                    try {
                        val report = CaveyRuntimeDiagnostics.run(applicationContext, call.method == "runBackground")
                        runOnUiThread { youtubeBusy = false; result.success(report) }
                    } catch (e: Exception) {
                        runOnUiThread { youtubeBusy = false; result.error("diagnostics_failed", e.javaClass.simpleName, null) }
                    } catch (e: LinkageError) {
                        runOnUiThread { youtubeBusy = false; result.error("runtime_linkage", e.javaClass.simpleName, null) }
                    }
                }
            }
        }
        // Local metadata editing uses the same serialized Python worker.
        MethodChannel(messenger, "cavey/local_audio_tags").setMethodCallHandler { call, result ->
            if (call.method != "prepare") {
                result.notImplemented()
            } else if (youtubeBusy) {
                result.error("busy", "Python runtime is busy", null)
            } else {
                val path = call.argument<String>("path") ?: ""
                val tags = call.argument<String>("tags") ?: ""
                val seconds = call.argument<Int>("expectedSeconds") ?: 0
                val cover = call.argument<ByteArray>("cover")
                youtubeBusy = true
                youtubeExecutor.execute {
                    try {
                        val value = CaveyLocalAudio.prepare(applicationContext, path, tags, seconds, cover)
                        runOnUiThread { youtubeBusy = false; result.success(value) }
                    } catch (e: Exception) {
                        runOnUiThread { youtubeBusy = false; result.error("local_audio_failed", e.javaClass.simpleName, null) }
                    } catch (e: LinkageError) {
                        runOnUiThread { youtubeBusy = false; result.error("runtime_linkage", e.javaClass.simpleName, null) }
                    }
                }
            }
        }
        // Deezer download uses the same serialized Python worker.
        MethodChannel(messenger, "cavey/deezer").setMethodCallHandler { call, result ->
            if (call.method != "download") {
                result.notImplemented()
            } else if (youtubeBusy) {
                result.error("busy", "Python runtime is busy", null)
            } else {
                val arl = call.argument<String>("arl") ?: ""
                val trackId = call.argument<Number>("trackId")?.toLong() ?: 0L
                val quality = call.argument<String>("quality") ?: "mp3"
                val outputDir = call.argument<String>("outputDir") ?: ""
                youtubeBusy = true
                youtubeExecutor.execute {
                    try {
                        val value = CaveyDeezer.download(applicationContext, arl, trackId, quality, outputDir)
                        runOnUiThread { youtubeBusy = false; result.success(value) }
                    } catch (e: Exception) {
                        runOnUiThread { youtubeBusy = false; result.error("deezer_failed", e.javaClass.simpleName, null) }
                    } catch (e: LinkageError) {
                        runOnUiThread { youtubeBusy = false; result.error("runtime_linkage", e.javaClass.simpleName, null) }
                    }
                }
            }
        }
        val youtubeChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "cavey/youtube")
        youtubeChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "download" -> startYoutubeDownload(
                    call.argument<String>("url") ?: "", youtubeChannel, result
                )
                "resolve" -> resolveYoutube(call.argument<String>("input") ?: "", call.argument<Boolean>("playlist") == true, result)
                "cancel" -> { youtubeCancelled = true; result.success(null) }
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

    companion object {
        private const val YT_RUNNER = """
import yt_dlp

def run(argv, cb):
    _, _, urls, opts = yt_dlp.parse_options(list(argv))
    def hook(d):
        if d.get('status') != 'downloading':
            return
        total = d.get('total_bytes') or d.get('total_bytes_estimate') or 0
        done = d.get('downloaded_bytes') or 0
        pct = done * 100.0 / total if total else 0.0
        cb.onProgress(float(pct), '[download] %.1f%%' % pct)
    opts['progress_hooks'] = [hook]
    with yt_dlp.YoutubeDL(opts) as ydl:
        return ydl.download(urls)

def resolve(value, playlist, qjs):
    import json, re
    # Public metadata only; no cookies, downloads or arbitrary extractor URLs.
    opts = {'quiet': True, 'skip_download': True, 'extract_flat': 'in_playlist',
            'playlistend': 100 if playlist else 15, 'noplaylist': not playlist, 'socket_timeout': 20}
    if qjs:
        opts['js_runtimes'] = {'quickjs': {'path': qjs}}
    with yt_dlp.YoutubeDL(opts) as ydl:
        info = ydl.extract_info(value if playlist or value.startswith('https://') else 'ytsearch15:' + value, download=False)
        out = []
        seen = set()
        rows = ((info or {}).get('entries') or []) if playlist or (info or {}).get('_type') in ('playlist', 'multi_video') else ([info] if info and info.get('id') else [])
        for row in rows:
            if not row:
                continue
            id = str(row.get('id') or '')
            if id in seen or not re.fullmatch(r'[A-Za-z0-9_-]{1,64}', id):
                continue
            seen.add(id)
            out.append({'id': id, 'title': row.get('title') or id,
                        'channel': row.get('channel') or row.get('uploader') or '',
                        'seconds': int(row.get('duration') or 0)})
        return json.dumps(out)
"""
    }
}
