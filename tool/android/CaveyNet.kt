package app.cavey.cave_player

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors

/// Скачивание файла целиком в нативном коде: байты идут из сети прямо в файл и не проходят через Dart.
/// В Dart защищённое соединение расшифровывается в главном изоляте с пересылкой каждого куска в
/// служебный поток — на телефоне это съедало больше половины главного потока при каждой смене трека
object CaveyNet {
    private val pool = Executors.newFixedThreadPool(3)

    /// Короткие запросы отдельно: не ждут в очереди за скачиванием целых треков
    private val quick = Executors.newCachedThreadPool()
    private val main = Handler(Looper.getMainLooper())

    fun attach(channel: MethodChannel) {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "download" -> {
                    val url = call.argument<String>("url")!!
                    val headers = call.argument<Map<String, String>>("headers") ?: emptyMap()
                    val path = call.argument<String>("path")!!
                    val append = call.argument<Boolean>("append") ?: false
                    val timeout = call.argument<Int>("timeoutMs") ?: 30000
                    pool.execute {
                        val out = try {
                            download(url, headers, path, append, timeout)
                        } catch (e: Exception) {
                            mapOf("error" to (e.message ?: e.javaClass.simpleName), "kind" to e.javaClass.simpleName)
                        }
                        main.post { result.success(out) }
                    }
                }
                "request" -> {
                    val method = call.argument<String>("method")!!
                    val url = call.argument<String>("url")!!
                    val headers = call.argument<Map<String, String>>("headers") ?: emptyMap()
                    val body = call.argument<ByteArray>("body")
                    val timeout = call.argument<Int>("timeoutMs") ?: 60000
                    quick.execute {
                        val out = try {
                            request(method, url, headers, body, timeout)
                        } catch (e: Exception) {
                            mapOf("error" to (e.message ?: e.javaClass.simpleName), "kind" to e.javaClass.simpleName)
                        }
                        main.post { result.success(out) }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    /// Обычный запрос: тело ответа целиком возвращается в Dart одним массивом
    private fun request(method: String, url: String, headers: Map<String, String>, body: ByteArray?, timeout: Int): Map<String, Any?> {
        val c = URL(url).openConnection() as HttpURLConnection
        try {
            c.connectTimeout = timeout
            c.readTimeout = timeout
            c.instanceFollowRedirects = true
            // HttpURLConnection не умеет PATCH; Google API понимает его через POST с заголовком-подменой
            if (method == "PATCH") {
                c.requestMethod = "POST"
                c.setRequestProperty("X-HTTP-Method-Override", "PATCH")
            } else {
                c.requestMethod = method
            }
            for ((k, v) in headers) {
                if (k.equals("content-length", ignoreCase = true)) continue
                c.setRequestProperty(k, v)
            }
            if (body != null && (method != "GET" && method != "HEAD")) {
                c.doOutput = true
                c.setFixedLengthStreamingMode(body.size)
                c.outputStream.use { it.write(body) }
            }
            val status = c.responseCode
            val hdrs = HashMap<String, String>()
            for ((k, v) in c.headerFields) if (k != null) hdrs[k.lowercase()] = v.joinToString(",")
            val stream = if (status >= 400) c.errorStream else c.inputStream
            val bytes = stream?.use { it.readBytes() } ?: ByteArray(0)
            // Соединение не закрываем: Android вернёт его в пул, и следующий запрос к Диску
            // обойдётся без нового защищённого рукопожатия
            return mapOf("status" to status, "headers" to hdrs, "body" to bytes)
        } catch (e: Exception) {
            c.disconnect()
            throw e
        }
    }

    private fun download(url: String, headers: Map<String, String>, path: String, append: Boolean, timeout: Int): Map<String, Any?> {
        val c = URL(url).openConnection() as HttpURLConnection
        try {
            c.connectTimeout = timeout
            c.readTimeout = timeout
            c.instanceFollowRedirects = true
            for ((k, v) in headers) c.setRequestProperty(k, v)
            val status = c.responseCode
            val hdrs = HashMap<String, String>()
            for ((k, v) in c.headerFields) if (k != null) hdrs[k.lowercase()] = v.joinToString(",")
            if (status !in 200..299) {
                val body = try {
                    (c.errorStream ?: c.inputStream)?.use { it.readBytes().decodeToString().take(4000) } ?: ""
                } catch (_: Exception) { "" }
                return mapOf("status" to status, "headers" to hdrs, "body" to body, "written" to 0L)
            }
            var written = 0L
            c.inputStream.use { input ->
                FileOutputStream(File(path), append && status == 206).use { output ->
                    val buf = ByteArray(256 * 1024)
                    while (true) {
                        val n = input.read(buf)
                        if (n < 0) break
                        output.write(buf, 0, n)
                        written += n
                    }
                }
            }
            return mapOf("status" to status, "headers" to hdrs, "written" to written)
        } catch (e: Exception) {
            c.disconnect()
            throw e
        }
    }
}
