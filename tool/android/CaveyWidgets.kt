package app.cavey.cave_player

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Shader
import android.os.SystemClock
import android.view.KeyEvent
import android.widget.RemoteViews
import java.io.File

/// Виджеты рабочего стола. Данные о треке пишет Dart (канал cavey/widget) в SharedPreferences,
/// кнопки шлют обычные медиакнопки в приёмник audio_service — как кнопки наушников.
object CaveyWidgetData {
    private const val PREFS = "cavey_widget"

    fun save(context: Context, title: String, artist: String, playing: Boolean, cover: String?, progress: Int, pos: String) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putString("title", title)
            .putString("artist", artist)
            .putBoolean("playing", playing)
            .putString("cover", cover ?: "")
            .putInt("progress", progress)
            .putString("pos", pos)
            .apply()
    }

    fun progress(c: Context) = c.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getInt("progress", 0)
    fun pos(c: Context) = c.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString("pos", "") ?: ""

    fun title(c: Context) = c.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString("title", "") ?: ""
    fun artist(c: Context) = c.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString("artist", "") ?: ""
    fun playing(c: Context) = c.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean("playing", false)
    fun cover(c: Context) = c.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString("cover", "") ?: ""

    fun refreshAll(context: Context) {
        val m = AppWidgetManager.getInstance(context)
        for (cls in listOf(PlateWidget::class.java, NowPlayingWidget::class.java, CoverWidget::class.java, WaveWidget::class.java)) {
            val ids = m.getAppWidgetIds(ComponentName(context, cls))
            if (ids.isEmpty()) continue
            val i = Intent(context, cls).setAction(AppWidgetManager.ACTION_APPWIDGET_UPDATE)
                .putExtra(AppWidgetManager.EXTRA_APPWIDGET_IDS, ids)
            context.sendBroadcast(i)
        }
    }

    /// Обложка со скруглёнными углами: RemoteViews не умеет обрезать картинку сам
    fun roundedCover(path: String, px: Int, radius: Float): Bitmap? {
        if (path.isEmpty()) return null
        val f = File(path)
        if (!f.exists()) return null
        return try {
            val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(path, opts)
            var sample = 1
            while (opts.outWidth / (sample * 2) >= px && opts.outHeight / (sample * 2) >= px) sample *= 2
            val src = BitmapFactory.decodeFile(path, BitmapFactory.Options().apply { inSampleSize = sample }) ?: return null
            val scaled = Bitmap.createScaledBitmap(src, px, px, true)
            val out = Bitmap.createBitmap(px, px, Bitmap.Config.ARGB_8888)
            val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { shader = BitmapShader(scaled, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP) }
            Canvas(out).drawRoundRect(RectF(0f, 0f, px.toFloat(), px.toFloat()), radius, radius, paint)
            out
        } catch (e: Throwable) {
            null
        }
    }

    /// Полоса обложки для плашки: слева скругление капсулы, вправо растворяется — как в мини-плеере
    fun fadedStrip(path: String, w: Int, h: Int): Bitmap? {
        if (path.isEmpty() || !File(path).exists()) return null
        return try {
            val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(path, opts)
            var sample = 1
            while (opts.outWidth / (sample * 2) >= w && opts.outHeight / (sample * 2) >= w) sample *= 2
            val src = BitmapFactory.decodeFile(path, BitmapFactory.Options().apply { inSampleSize = sample }) ?: return null
            val side = minOf(src.width, src.height)
            val crop = Bitmap.createBitmap(src, (src.width - side) / 2, (src.height - side) / 2, side, side)
            val scaled = Bitmap.createScaledBitmap(crop, w, w, true)
            val out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(out)
            val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { shader = BitmapShader(scaled, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP) }
            val m = android.graphics.Matrix().apply { setTranslate(0f, -(w - h) / 2f) }
            (paint.shader as BitmapShader).setLocalMatrix(m)
            // Слева капсула: скругление на всю высоту, справа край уходит за пределы и растворяется
            val r = h / 2f
            canvas.drawRoundRect(RectF(0f, 0f, w + r, h.toFloat()), r, r, paint)
            val fade = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                shader = android.graphics.LinearGradient(0f, 0f, w.toFloat(), 0f,
                    intArrayOf(0xFF000000.toInt(), 0xFF000000.toInt(), 0x00000000), floatArrayOf(0f, 0.5f, 1f), Shader.TileMode.CLAMP)
                xfermode = android.graphics.PorterDuffXfermode(android.graphics.PorterDuff.Mode.DST_IN)
            }
            canvas.drawRect(0f, 0f, w.toFloat(), h.toFloat(), fade)
            out
        } catch (e: Throwable) {
            null
        }
    }

    fun mediaButton(context: Context, keyCode: Int): PendingIntent {
        val intent = Intent(Intent.ACTION_MEDIA_BUTTON)
            .setComponent(ComponentName(context, "com.ryanheise.audioservice.MediaButtonReceiver"))
            .putExtra(Intent.EXTRA_KEY_EVENT, KeyEvent(SystemClock.uptimeMillis(), SystemClock.uptimeMillis(), KeyEvent.ACTION_DOWN, keyCode, 0))
        return PendingIntent.getBroadcast(context, keyCode, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    fun openApp(context: Context, action: String, code: Int): PendingIntent {
        val intent = Intent(context, MainActivity::class.java)
            .setAction("app.cavey.cave_player.WIDGET_$action")
            .putExtra("cavey_action", action)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        return PendingIntent.getActivity(context, code, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }
}

class NowPlayingWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val title = CaveyWidgetData.title(context)
        val artist = CaveyWidgetData.artist(context)
        val playing = CaveyWidgetData.playing(context)
        val cover = CaveyWidgetData.roundedCover(CaveyWidgetData.cover(context), 256, 28f)
        for (id in ids) {
            val v = RemoteViews(context.packageName, R.layout.cavey_widget_now)
            v.setTextViewText(R.id.cw_title, if (title.isEmpty()) "Cavey" else title)
            v.setTextViewText(R.id.cw_artist, if (title.isEmpty()) "Нажми, чтобы включить музыку" else artist)
            if (cover != null) v.setImageViewBitmap(R.id.cw_cover, cover) else v.setImageViewResource(R.id.cw_cover, R.drawable.cavey_widget_cover)
            v.setImageViewResource(R.id.cw_play, if (playing) R.drawable.cavey_ic_pause else R.drawable.cavey_ic_play)
            v.setOnClickPendingIntent(R.id.cw_root, CaveyWidgetData.openApp(context, "open", 11))
            v.setOnClickPendingIntent(R.id.cw_play, CaveyWidgetData.mediaButton(context, KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE))
            v.setOnClickPendingIntent(R.id.cw_next, CaveyWidgetData.mediaButton(context, KeyEvent.KEYCODE_MEDIA_NEXT))
            v.setOnClickPendingIntent(R.id.cw_prev, CaveyWidgetData.mediaButton(context, KeyEvent.KEYCODE_MEDIA_PREVIOUS))
            manager.updateAppWidget(id, v)
        }
    }
}

class CoverWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val playing = CaveyWidgetData.playing(context)
        val cover = CaveyWidgetData.roundedCover(CaveyWidgetData.cover(context), 400, 56f)
        for (id in ids) {
            val v = RemoteViews(context.packageName, R.layout.cavey_widget_cover)
            if (cover != null) v.setImageViewBitmap(R.id.cw_cover, cover) else v.setImageViewResource(R.id.cw_cover, R.drawable.cavey_widget_cover)
            v.setImageViewResource(R.id.cw_play, if (playing) R.drawable.cavey_ic_pause else R.drawable.cavey_ic_play)
            v.setOnClickPendingIntent(R.id.cw_root, CaveyWidgetData.openApp(context, "open", 12))
            v.setOnClickPendingIntent(R.id.cw_play, CaveyWidgetData.mediaButton(context, KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE))
            manager.updateAppWidget(id, v)
        }
    }
}

class WaveWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        for (id in ids) {
            val v = RemoteViews(context.packageName, R.layout.cavey_widget_wave)
            v.setOnClickPendingIntent(R.id.cw_root, CaveyWidgetData.openApp(context, "wave", 13))
            manager.updateAppWidget(id, v)
        }
    }
}


/// Плашка 4×1 — тот же мини-плеер, что в приложении: обложка растворяется в капсулу, пауза, «следующий»,
/// жёлтая полоска прогресса. Ничего не играет — помнит прошлый трек и продолжает с того же места
class PlateWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val title = CaveyWidgetData.title(context)
        val artist = CaveyWidgetData.artist(context)
        val playing = CaveyWidgetData.playing(context)
        val pos = CaveyWidgetData.pos(context)
        val strip = CaveyWidgetData.fadedStrip(CaveyWidgetData.cover(context), 224, 128)
        for (id in ids) {
            val v = RemoteViews(context.packageName, R.layout.cavey_widget_plate)
            if (title.isEmpty()) {
                v.setTextViewText(R.id.cw_title, "Cavey")
                v.setTextViewText(R.id.cw_artist, "Нажми, чтобы включить музыку")
            } else {
                v.setTextViewText(R.id.cw_title, title)
                v.setTextViewText(R.id.cw_artist, if (!playing && pos.isNotEmpty()) "Продолжить с $pos" else artist)
            }
            if (strip != null) v.setImageViewBitmap(R.id.cw_strip, strip) else v.setImageViewBitmap(R.id.cw_strip, Bitmap.createBitmap(1, 1, Bitmap.Config.ARGB_8888))
            v.setImageViewResource(R.id.cw_play, if (playing) R.drawable.cavey_ic_pause else R.drawable.cavey_ic_play)
            v.setProgressBar(R.id.cw_progress, 1000, CaveyWidgetData.progress(context), false)
            v.setOnClickPendingIntent(R.id.cw_root, CaveyWidgetData.openApp(context, "open", 14))
            v.setOnClickPendingIntent(R.id.cw_play, CaveyWidgetData.mediaButton(context, KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE))
            v.setOnClickPendingIntent(R.id.cw_next, CaveyWidgetData.mediaButton(context, KeyEvent.KEYCODE_MEDIA_NEXT))
            manager.updateAppWidget(id, v)
        }
    }
}
