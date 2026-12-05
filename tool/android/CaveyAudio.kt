package app.cavey.cave_player

import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import androidx.annotation.OptIn
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionParameters.AudioOffloadPreferences
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/// Звуковой движок Android: Media3 ExoPlayer, настроенный на минимум работы процессора.
/// - динамическое расписание: поток воспроизведения спит, пока в буфере есть звук, а не просыпается
///   100 раз в секунду, как по умолчанию;
/// - audio offload: где телефон умеет (здесь — MP3), звук декодирует звуковой процессор;
/// - в Dart уходят только смены состояния; позицию между ними Dart досчитывает по часам.
/// Несколько проигрывателей по id — для плавного перехода между треками.
/// Один на процесс: Flutter-движок (с ним и плееры) переживает пересоздание окна, а каналы при этом
/// подключаются заново — проигрыватели остаются прежними
@OptIn(UnstableApi::class)
object CaveyAudio {
    private lateinit var context: Context
    private val players = HashMap<Int, ExoPlayer>()
    private val main = Handler(Looper.getMainLooper())
    private var sink: EventChannel.EventSink? = null

    fun attach(context: Context, messenger: BinaryMessenger) {
        this.context = context.applicationContext
        EventChannel(messenger, "cavey/audio/events").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) { sink = events }
            override fun onCancel(arguments: Any?) { sink = null }
        })
        MethodChannel(messenger, "cavey/audio").setMethodCallHandler { call, result ->
            val id = call.argument<Int>("id") ?: 0
            try {
                when (call.method) {
                    "create" -> { create(id); result.success(null) }
                    "open" -> {
                        open(
                            id,
                            call.argument<String>("uri")!!,
                            call.argument<Map<String, String>>("headers") ?: emptyMap(),
                            call.argument<Boolean>("play") ?: true,
                        )
                        result.success(null)
                    }
                    "play" -> { players[id]?.play(); result.success(null) }
                    "pause" -> { players[id]?.pause(); result.success(null) }
                    "seek" -> { players[id]?.seekTo((call.argument<Number>("ms") ?: 0).toLong()); result.success(null) }
                    "volume" -> { players[id]?.volume = (call.argument<Double>("v") ?: 1.0).toFloat(); result.success(null) }
                    "stop" -> { players[id]?.stop(); result.success(null) }
                    "position" -> result.success(players[id]?.currentPosition ?: 0L)
                    "dispose" -> { players.remove(id)?.release(); result.success(null) }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("audio", e.message, null)
            }
        }
    }

    private fun create(id: Int) {
        if (players.containsKey(id)) return
        val p = ExoPlayer.Builder(context)
            .setAudioAttributes(
                AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_MUSIC).build(),
                false, // фокусом звука управляет сам плеер (audio_session)
            )
            .setHandleAudioBecomingNoisy(false)
            .setWakeMode(C.WAKE_MODE_NETWORK)
            .experimentalSetDynamicSchedulingEnabled(true)
            .build()
        p.trackSelectionParameters = p.trackSelectionParameters.buildUpon()
            .setAudioOffloadPreferences(
                AudioOffloadPreferences.Builder()
                    .setAudioOffloadMode(AudioOffloadPreferences.AUDIO_OFFLOAD_MODE_ENABLED)
                    .setIsGaplessSupportRequired(false)
                    .setIsSpeedChangeSupportRequired(false)
                    .build()
            )
            .build()
        p.addListener(object : Player.Listener {
            override fun onEvents(player: Player, events: Player.Events) {
                if (events.containsAny(
                        Player.EVENT_PLAYBACK_STATE_CHANGED, Player.EVENT_IS_PLAYING_CHANGED,
                        Player.EVENT_PLAY_WHEN_READY_CHANGED, Player.EVENT_POSITION_DISCONTINUITY,
                        Player.EVENT_TIMELINE_CHANGED, Player.EVENT_MEDIA_ITEM_TRANSITION,
                    )
                ) send(id, player, null)
            }

            override fun onPlayerError(error: PlaybackException) {
                send(id, p, "${error.errorCodeName}: ${error.message ?: ""}".trim())
            }
        })
        players[id] = p
    }

    private fun open(id: Int, uri: String, headers: Map<String, String>, play: Boolean) {
        create(id)
        val p = players[id]!!
        val http = DefaultHttpDataSource.Factory()
            .setAllowCrossProtocolRedirects(true)
            .setConnectTimeoutMs(20000)
            .setReadTimeoutMs(20000)
            .setDefaultRequestProperties(headers)
        val source = ProgressiveMediaSource.Factory(DefaultDataSource.Factory(context, http))
            .createMediaSource(MediaItem.fromUri(if (uri.startsWith("/")) Uri.fromFile(java.io.File(uri)) else Uri.parse(uri)))
        p.setMediaSource(source)
        p.playWhenReady = play
        p.prepare()
    }

    private fun send(id: Int, p: Player, error: String?) {
        val s = sink ?: return
        val dur = p.duration
        val ev = hashMapOf<String, Any?>(
            "id" to id,
            "position" to p.currentPosition,
            "duration" to if (dur == C.TIME_UNSET) 0L else dur,
            "playing" to (p.playWhenReady && p.playbackState != Player.STATE_ENDED),
            "advancing" to p.isPlaying,
            "buffering" to (p.playbackState == Player.STATE_BUFFERING),
            "completed" to (p.playbackState == Player.STATE_ENDED),
            "error" to error,
        )
        main.post { s.success(ev) }
    }

}
