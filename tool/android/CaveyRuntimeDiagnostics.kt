package app.cavey.cave_player

import android.content.Context
import android.media.MediaMetadataRetriever
import android.os.Build
import android.os.Debug
import android.os.SystemClock
import com.chaquo.python.Python
import dev.ffmpegkit_maintained.ytdlp.YtDlp
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong

/** Fixed offline diagnostics; no arbitrary script, URL, credentials or provider. */
object CaveyRuntimeDiagnostics {
    fun run(context: Context, background: Boolean = false): String {
        val start = SystemClock.elapsedRealtime()
        val beforePss = Debug.getPss()
        val peakPss = AtomicLong(beforePss)
        val sampler = Executors.newSingleThreadScheduledExecutor()
        val scratch = File(context.cacheDir, "python-check-" + UUID.randomUUID())
        check(scratch.mkdir())
        val report = JSONObject()
        val checks = JSONArray()
        report.put("checks", checks)
        report.put("abi", Build.SUPPORTED_ABIS.joinToString(", "))
        report.put("android_sdk", Build.VERSION.SDK_INT)
        report.put("cpu_count", Runtime.getRuntime().availableProcessors())
        report.put("mode", if (background) "background" else "stress")
        report.put("worker_start_epoch_ms", System.currentTimeMillis())
        fun record(name: String, status: String, detail: String) {
            checks.put(JSONObject().put("name", name).put("status", status).put("detail", detail))
        }
        try {
            sampler.scheduleWithFixedDelay({
                try {
                    val pss = Debug.getPss()
                    peakPss.set(maxOf(peakPss.get(), pss))
                } catch (_: Exception) {}
            }, 0, 500, TimeUnit.MILLISECONDS)
            if (!background) for ((file, label) in listOf("a.mp3" to "MP3", "c.flac" to "FLAC")) {
                try {
                    val dest = File(scratch, file)
                    context.assets.open("cavey_diagnostics/" + file).use { input ->
                        dest.outputStream().use { output -> input.copyTo(output) }
                    }
                    val reader = MediaMetadataRetriever()
                    try {
                        reader.setDataSource(dest.absolutePath)
                        val ms = reader.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L
                        check(ms > 0)
                        record("Android " + label, "pass", "duration_ms=" + ms + ", bytes=" + dest.length())
                    } finally {
                        reader.release()
                    }
                } catch (e: Exception) {
                    record("Android " + label, "fail", e.javaClass.simpleName)
                }
            }
            try {
                // Initialization only; no yt-dlp command or network update.
                YtDlp.init(context)
                val py = Python.getInstance()
                val scope = py.getBuiltins().callAttr("dict")
                val script = context.assets.open("cavey_diagnostics/runtime_diagnostics.py")
                    .bufferedReader(Charsets.UTF_8).use { it.readText() }
                py.getBuiltins().callAttr("exec", script, scope)
                val payload = if (background) {
                    JSONObject(scope.callAttr("get", "run_background").call().toString())
                } else {
                    // Stable private zip, keyed by APK update time. Imported modules
                    // may retain __path__ references after the diagnostics return.
                    val stamp = context.packageManager.getPackageInfo(context.packageName, 0).lastUpdateTime
                    val deps = File(context.codeCacheDir, "cavey-diag-dependencies-" + stamp + ".zip")
                    if (!deps.exists()) {
                        val temp = File(context.codeCacheDir, deps.name + ".part")
                        try {
                            context.assets.open("cavey_diagnostics/dependencies.zip").use { input ->
                                temp.outputStream().use { output -> input.copyTo(output) }
                            }
                            check(temp.renameTo(deps))
                        } finally {
                            temp.delete()
                        }
                    }
                    JSONObject(scope.callAttr("get", "run").call(scratch.absolutePath, deps.absolutePath).toString())
                }
                if (background) {
                    for (key in listOf("heartbeat_elapsed_ms", "heartbeat_max_gap_ms", "heartbeat_ticks")) {
                        report.put(key, payload.optLong(key))
                    }
                }
                report.put("python", payload.optString("python", "unknown"))
                report.put("python_machine", payload.optString("machine", "unknown"))
                val results = payload.getJSONArray("checks")
                for (i in 0 until results.length()) checks.put(results.getJSONObject(i))
                record("Chaquopy runtime", "pass", "Executed embedded Python")
            } catch (e: Exception) {
                record("Chaquopy runtime", "fail", e.javaClass.simpleName)
            } catch (e: LinkageError) {
                record("Chaquopy runtime", "fail", e.javaClass.simpleName)
            }
        } finally {
            sampler.shutdownNow()
            sampler.awaitTermination(2, TimeUnit.SECONDS)
            scratch.deleteRecursively()
        }
        // Whole-process PSS sampled every 500 ms, not an exact allocation peak.
        val afterPss = Debug.getPss()
        report.put("process_pss_before_kib", beforePss)
        report.put("process_pss_after_kib", afterPss)
        report.put("process_pss_sampled_peak_kib", maxOf(peakPss.get(), beforePss, afterPss))
        report.put("pss_sample_interval_ms", 500)
        report.put("worker_end_epoch_ms", System.currentTimeMillis())
        report.put("elapsed_ms", SystemClock.elapsedRealtime() - start)
        return report.toString()
    }
}
