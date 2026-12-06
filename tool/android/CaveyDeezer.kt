package app.cavey.cave_player

import android.content.Context
import com.chaquo.python.Python
import dev.ffmpegkit_maintained.ytdlp.YtDlp
import org.json.JSONObject
import java.io.File
import java.util.UUID

/** Скачивает полный трек с Deezer через Python-мост. */
object CaveyDeezer {
    /** Извлекает dependencies.zip из assets (как в CaveyLocalAudio). */
    fun dependencies(context: Context): File {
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
        return deps
    }

    /**
     * Скачивает полный трек с Deezer.
     * @return JSON: {"path": "...", "seconds": 180, "format": "mp3", "error": null}
     */
    fun download(context: Context, arl: String, trackId: Long, quality: String, outputDir: String): String {
        val workDir = File(outputDir).apply { mkdirs() }
        val taskDir = File(workDir, "deezer-" + UUID.randomUUID())
        check(taskDir.mkdir())
        var keep = false
        try {
            YtDlp.init(context) // Инициализируем Python (как в CaveyLocalAudio)
            val py = Python.getInstance()
            py.getModule("sys").get("path")!!.callAttr("insert", 0, dependencies(context).path)
            val scope = py.getBuiltins().callAttr("dict")
            val script = context.assets.open("cavey_diagnostics/deezer_bridge.py")
                .bufferedReader(Charsets.UTF_8).use { it.readText() }
            py.getBuiltins().callAttr("exec", script, scope)
            val resultObject = scope.callAttr("get", "deezer_download").call(
                arl, trackId, quality, taskDir.path
            )
            val result = py.getModule("json").callAttr("dumps", resultObject).toString()
            val payload = JSONObject(result)
            if (payload.has("path") && !payload.isNull("path")) {
                val out = File(payload.getString("path")).canonicalFile
                check(out.parentFile == taskDir.canonicalFile && out.isFile)
                keep = true
            }
            return result
        } finally {
            if (!keep) taskDir.deleteRecursively()
        }
    }
}
