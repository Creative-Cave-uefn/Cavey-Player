package app.cavey.cave_player

import android.content.Context
import com.chaquo.python.Python
import dev.ffmpegkit_maintained.ytdlp.YtDlp
import org.json.JSONObject
import java.io.File
import java.util.UUID

/** Tags only the explicitly selected, private local-file copy. No acquisition API. */
object CaveyLocalAudio {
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

    fun prepare(context: Context, path: String, tags: String, seconds: Int, cover: ByteArray?): String {
        val incoming = File(context.cacheDir, "incoming").canonicalFile
        val input = File(path).canonicalFile
        require(input.path.startsWith(incoming.path + File.separator))
        require(input.isFile && input.length() in 1L..(1024L * 1024L * 1024L))
        require(tags.length <= 32768 && seconds >= 0)
        val outputDir = File(incoming, "catalog-" + UUID.randomUUID())
        check(outputDir.mkdir())
        var keep = false
        try {
            val coverFile = File(outputDir, "cover.bin")
            if (cover != null && cover.size <= 8 * 1024 * 1024) coverFile.writeBytes(cover)
            YtDlp.init(context)
            val py = Python.getInstance()
            val scope = py.getBuiltins().callAttr("dict")
            val script = context.assets.open("cavey_diagnostics/local_audio_tags.py")
                .bufferedReader(Charsets.UTF_8).use { it.readText() }
            py.getBuiltins().callAttr("exec", script, scope)
            val payload = JSONObject(scope.callAttr("get", "prepare_local").call(
                input.path, outputDir.path, tags, seconds, coverFile.path, dependencies(context).path
            ).toString())
            if (payload.has("path")) {
                val out = File(payload.getString("path")).canonicalFile
                check(out.parentFile == outputDir.canonicalFile && out.isFile)
                keep = true
            }
            return payload.toString()
        } finally {
            File(outputDir, "cover.bin").delete()
            if (!keep) outputDir.deleteRecursively()
        }
    }
}
