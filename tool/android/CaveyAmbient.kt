package app.cavey.cave_player

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.drawable.GradientDrawable
import android.view.View
import android.widget.FrameLayout
import android.opengl.GLES20
import android.opengl.GLSurfaceView
import android.opengl.GLUtils
import android.view.Choreographer
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import javax.microedition.khronos.egl.EGLConfig
import javax.microedition.khronos.opengles.GL10
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

/**
 * Живой фон под прозрачным Flutter: размытая обложка (основа + три пятна) плывёт и вращается.
 *
 * Почему так. Любой кадр обычного окна Android на этом железе стоит ~8 мс процессора (обход View, HWUI,
 * отправка буфера), и непрерывные 60 кадров съедали полядра — что во Flutter, что в нативных View.
 * Здесь фон рисует свой OpenGL-поток в отдельную поверхность маленького размера (в [SCALE] раз меньше
 * экрана по каждой стороне), а растягивает её на весь экран композитор дисплея — бесплатно. Окно и
 * основной поток в кадрах фона не участвуют. Фон размытый, поэтому низкое разрешение не видно.
 *
 * Картинки (основа и три пятна в PNG) готовит Dart один раз на трек.
 */
class CaveyAmbient(context: Context) : FrameLayout(context) {
    private val surface: AmbientSurface = GlAmbient(context)

    private var currentKey: String? = null
    private var clock = 0.0
    private var speed = 0.0
    private var playing = false
    private var visible = true
    private var lastFrame = 0L
    private var running = false
    private var fadeUntil = 0L
    private val frame = Choreographer.FrameCallback { tick() }

    init {
        addView(surface as View, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
    }

    /** Новая обложка: [images] — основа и три пятна в PNG. null — фирменное свечение */
    fun show(key: String?, images: List<ByteArray>?): Boolean {
        if (key == currentKey && key != null) return true
        // Reject incomplete/invalid textures rather than marking their key as
        // displayed and leaving the previous color on screen.
        val bitmaps: List<Bitmap>? = if (key == null) null else {
            if (images == null || images.size != 4) return false
            val decoded = ArrayList<Bitmap>(4)
            for (bytes in images) {
                val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
                if (bitmap == null) {
                    decoded.forEach { it.recycle() }
                    return false
                }
                decoded.add(bitmap)
            }
            decoded
        }
        currentKey = key
        surface.setImages(key, bitmaps, System.nanoTime())
        fadeUntil = System.nanoTime() + FADE_NS
        update(force = true)
        return true
    }

    fun status(): Map<String, Any?> = mapOf("requested" to currentKey, "rendered" to surface.renderedKey())

    fun setPlaying(on: Boolean) {
        playing = on
        // Render at once, including a stopped surface, before resuming the drift.
        // Restart the clock after a settings pause instead of waiting for new art.
        lastFrame = 0L
        update(force = true)
        if (visible) draw()
    }

    /** Окно видно (приложение не свёрнуто, экран включён) */
    fun setShown(on: Boolean) {
        if (visible == on) return
        visible = on
        if (on) {
            surface.resume()
        } else {
            surface.pause()
        }
        update(force = on)
        if (on) draw()
    }

    /** Скорость: медленный дрейф, пока играет музыка; на паузе фон плавно останавливается */
    private fun target(): Double = if (playing) DRIFT else 0.0

    private fun fading() = System.nanoTime() < fadeUntil

    private fun update(force: Boolean = false) {
        val run = visible && (target() > 0 || speed > STOP || fading())
        if (run && !running) {
            running = true
            lastFrame = 0L
            Choreographer.getInstance().postFrameCallback(frame)
        } else if (!run && running) {
            running = false
            Choreographer.getInstance().removeFrameCallback(frame)
        }
        if (force && !running) draw()
    }

    private fun tick() {
        if (!running) return
        val now = System.nanoTime()
        val dt = if (lastFrame == 0L) 0.0 else min((now - lastFrame) / 1e9, 0.1)
        lastFrame = now
        val target = target()
        // Разгон быстрый (касание — сразу живо), замедление мягкое
        val rate = if (target > speed) 3.0 else 0.6
        speed += (target - speed) * min(1.0, dt * rate)
        clock += dt * speed
        draw()
        if (target == 0.0 && speed < STOP && !fading()) {
            running = false
            return
        }
        // Быстрое движение и смена обложки — каждый кадр экрана; медленный дрейф — реже
        if (speed > DRIFT * 1.5 || fading()) {
            Choreographer.getInstance().postFrameCallback(frame)
        } else {
            Choreographer.getInstance().postFrameCallbackDelayed(frame, 1000L / DRIFT_FPS - 8)
        }
    }

    private fun draw() = surface.render(clock)

    companion object {
        /**
         * Фон всегда идёт медленным дрейфом с жёстким потолком частоты. Каждый кадр, выпущенный приложением,
         * стоит на этом телефоне ~8 мс процессора, как его ни рисуй: 60 кадров фона — полядра, 4 — около 3%.
         * Движение в 7 раз медленнее прежнего, шаг сильно размытой картинки между кадрами не виден
         */
        const val DRIFT = 0.15
        const val DRIFT_FPS = 4L

        const val STOP = 0.01
        const val FADE_NS = 600_000_000L

        /** Во сколько раз буфер фона меньше экрана */
        const val SCALE = 4

        const val BG = 0xFF0E1122.toInt() // C.bg
    }
}

interface AmbientSurface {
    fun setImages(key: String?, bitmaps: List<Bitmap>?, at: Long)
    fun renderedKey(): String?
    fun render(clock: Double)
    fun resume()
    fun pause()
}

/** Фон рисует свой OpenGL-поток в маленький буфер, растягивает его композитор дисплея */
class GlAmbient(context: Context) : GLSurfaceView(context), AmbientSurface {
    private val renderer = AmbientRenderer()

    init {
        setEGLContextClientVersion(2)
        setEGLConfigChooser(8, 8, 8, 8, 0, 0)
        preserveEGLContextOnPause = true
        setRenderer(renderer)
        renderMode = RENDERMODE_WHEN_DIRTY
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        // Буфер маленький, на экран его растягивает композитор
        val k = CaveyAmbient.SCALE
        if (w > 0 && h > 0) holder.setFixedSize((w + k - 1) / k, (h + k - 1) / k)
    }

    override fun setImages(key: String?, bitmaps: List<Bitmap>?, at: Long) = renderer.setNext(key, bitmaps, at)
    override fun renderedKey(): String? = renderer.renderedKey

    override fun render(clock: Double) {
        renderer.clock = clock
        requestRender()
    }

    override fun resume() = onResume()
    override fun pause() = onPause()
}

/** Рисует на своём GL-потоке: фон, слои обложки (старой и проявляющейся новой), затемнение */
private class AmbientRenderer : GLSurfaceView.Renderer {
    @Volatile var clock = 0.0

    @Volatile var renderedKey: String? = null
        private set

    private class Set(val key: String?, val bitmaps: List<Bitmap>?) {
        var textures: IntArray? = null
    }

    private val lock = Any()
    private var pending: Set? = null
    private var pendingAt = 0L
    private var cur: Set? = null
    private var prev: Set? = null
    private var curAt = 0L
    private var brand: Bitmap? = null
    private var brandTex = 0

    private var program = 0
    private var aPos = 0
    private var aUv = 0
    private var aColor = 0
    private var uTex = 0
    private var uUseTex = 0
    private var w = 1
    private var h = 1
    private val buf: FloatBuffer = ByteBuffer.allocateDirect(4 * 8 * 4).order(ByteOrder.nativeOrder()).asFloatBuffer()

    fun setNext(key: String?, bitmaps: List<Bitmap>?, at: Long) = synchronized(lock) {
        pending = Set(key, bitmaps)
        pendingAt = at
    }

    override fun onSurfaceCreated(gl: GL10?, config: EGLConfig?) {
        program = link(
            """
            attribute vec2 aPos; attribute vec2 aUv; attribute vec4 aColor;
            varying vec2 vUv; varying vec4 vColor;
            void main() { gl_Position = vec4(aPos, 0.0, 1.0); vUv = aUv; vColor = aColor; }
            """,
            """
            precision mediump float;
            varying vec2 vUv; varying vec4 vColor; uniform sampler2D uTex; uniform float uUseTex;
            void main() { gl_FragColor = mix(vColor, texture2D(uTex, vUv) * vColor.a, uUseTex); }
            """,
        )
        aPos = GLES20.glGetAttribLocation(program, "aPos")
        aUv = GLES20.glGetAttribLocation(program, "aUv")
        aColor = GLES20.glGetAttribLocation(program, "aColor")
        uTex = GLES20.glGetUniformLocation(program, "uTex")
        uUseTex = GLES20.glGetUniformLocation(program, "uUseTex")
        // Контекст новый: текстуры загрузим заново из сохранённых картинок
        cur?.textures = null
        prev?.textures = null
        brandTex = 0
        renderedKey = null
    }

    override fun onSurfaceChanged(gl: GL10?, width: Int, height: Int) {
        w = max(width, 1)
        h = max(height, 1)
        GLES20.glViewport(0, 0, w, h)
        brand?.recycle()
        brand = makeBrand(w, h)
        if (brandTex != 0) GLES20.glDeleteTextures(1, intArrayOf(brandTex), 0)
        brandTex = 0
    }

    override fun onDrawFrame(gl: GL10?) {
        synchronized(lock) {
            pending?.let { p ->
                prev?.let { free(it) }
                prev = cur
                cur = p
                curAt = pendingAt
                pending = null
            }
        }
        val fade = min(1.0, (System.nanoTime() - curAt) / CaveyAmbient.FADE_NS.toDouble()).toFloat()
        if (fade >= 1f && prev != null) {
            free(prev!!)
            prev = null
        }
        GLES20.glClearColor(0x0E / 255f, 0x11 / 255f, 0x22 / 255f, 1f)
        GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
        GLES20.glUseProgram(program)
        GLES20.glEnable(GLES20.GL_BLEND)
        GLES20.glBlendFunc(GLES20.GL_ONE, GLES20.GL_ONE_MINUS_SRC_ALPHA) // картинки Android — с premultiplied alpha
        GLES20.glUniform1i(uTex, 0)

        // Под всем — фирменное свечение: видно, пока нет обложки, и сквозь проявление новой
        if (brandTex == 0) brand?.let { brandTex = upload(it) }
        val prevImage = prev?.bitmaps != null
        val brandAlpha = if (cur?.bitmaps == null) (if (prevImage) fade else 1f) else (if (prevImage) 0f else 1f - fade)
        if (brandAlpha > 0f && brandTex != 0) quadTex(brandTex, -1f, 1f, 1f, -1f, brandAlpha)

        prev?.let { if (it.bitmaps != null) layers(it, 1f - fade) }
        cur?.let { if (it.bitmaps != null) layers(it, fade) }

        // Затемнение: снизу темнее, там плеер и навигация
        gradient(0x40 / 255f, 0x8C / 255f)
        if (fade >= 1f) renderedKey = cur?.key
    }

    /** Те же движения, что были во Flutter: основа вращается, пятна ходят восьмёрками и «дышат» */
    private fun layers(s: Set, alpha: Float) {
        if (alpha <= 0f) return
        val tex = s.textures ?: s.bitmaps!!.map { upload(it) }.toIntArray().also { s.textures = it }
        val t = clock
        val fw = w.toDouble()
        val fh = h.toDouble()
        val m = max(fw, fh)
        fun breathe(sp: Double, p: Double) = 1 + 0.12 * sin(t * sp + p)
        fun layer(i: Int, rot: Double, x: Double, y: Double, scale: Double, a: Double) {
            val half = m * scale / 2
            val cx = fw / 2 + x
            val cy = fh / 2 + y
            val c = cos(rot) * half
            val sn = sin(rot) * half
            // Углы квадрата после поворота, в координатах экрана → NDC
            fun nx(px: Double) = (px / fw * 2 - 1).toFloat()
            fun ny(py: Double) = (1 - py / fh * 2).toFloat()
            buf.clear()
            val pts = arrayOf(
                doubleArrayOf(-1.0, -1.0, 0.0, 0.0), doubleArrayOf(1.0, -1.0, 1.0, 0.0),
                doubleArrayOf(-1.0, 1.0, 0.0, 1.0), doubleArrayOf(1.0, 1.0, 1.0, 1.0),
            )
            for (p in pts) {
                val px = cx + p[0] * c - p[1] * sn
                val py = cy + p[0] * sn + p[1] * c
                buf.put(nx(px)).put(ny(py)).put(p[2].toFloat()).put(p[3].toFloat())
                val k = (a * alpha).toFloat()
                buf.put(k).put(k).put(k).put(k)
            }
            drawBuf(tex[i])
        }
        layer(0, t * 0.16, sin(t * 0.33) * fw * 0.1, cos(t * 0.27) * fh * 0.1, 2.0 * breathe(0.4, 0.0), 0.9)
        layer(1, -t * 0.27 + 1.3, sin(t * 0.45 + 1) * fw * 0.38, sin(t * 0.9 + 2) * fh * 0.3, 1.2 * breathe(0.55, 1.0), 0.8)
        layer(2, t * 0.35 + 2.6, cos(t * 0.38 + 3) * fw * 0.4, sin(t * 0.76) * fh * 0.34, 0.95 * breathe(0.7, 2.0), 0.75)
        layer(3, t * 0.22 + 4.1, sin(t * 0.31 + 4) * fw * 0.3, cos(t * 0.62 + 1) * fh * 0.36, 0.75 * breathe(0.5, 3.0), 0.7)
    }

    private fun quadTex(tex: Int, l: Float, t: Float, r: Float, b: Float, a: Float) {
        buf.clear()
        for (v in arrayOf(
            floatArrayOf(l, t, 0f, 0f), floatArrayOf(r, t, 1f, 0f), floatArrayOf(l, b, 0f, 1f), floatArrayOf(r, b, 1f, 1f),
        )) buf.put(v[0]).put(v[1]).put(v[2]).put(v[3]).put(a).put(a).put(a).put(a)
        drawBuf(tex)
    }

    /** Чёрный градиент сверху вниз: [top] и [bottom] — непрозрачность */
    private fun gradient(top: Float, bottom: Float) {
        buf.clear()
        // x, y, u, v, затем цвет с premultiplied alpha: чёрный нужной прозрачности
        for (v in arrayOf(
            floatArrayOf(-1f, 1f, top), floatArrayOf(1f, 1f, top), floatArrayOf(-1f, -1f, bottom), floatArrayOf(1f, -1f, bottom),
        )) buf.put(v[0]).put(v[1]).put(0f).put(0f).put(0f).put(0f).put(0f).put(v[2])
        drawBuf(0)
    }

    private fun drawBuf(tex: Int) {
        GLES20.glUniform1f(uUseTex, if (tex != 0) 1f else 0f)
        if (tex != 0) {
            GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, tex)
        }
        val stride = 8 * 4
        buf.position(0)
        GLES20.glVertexAttribPointer(aPos, 2, GLES20.GL_FLOAT, false, stride, buf)
        GLES20.glEnableVertexAttribArray(aPos)
        buf.position(2)
        GLES20.glVertexAttribPointer(aUv, 2, GLES20.GL_FLOAT, false, stride, buf)
        GLES20.glEnableVertexAttribArray(aUv)
        buf.position(4)
        GLES20.glVertexAttribPointer(aColor, 4, GLES20.GL_FLOAT, false, stride, buf)
        GLES20.glEnableVertexAttribArray(aColor)
        GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
    }

    private fun upload(b: Bitmap): Int {
        val ids = IntArray(1)
        GLES20.glGenTextures(1, ids, 0)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, ids[0])
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
        GLUtils.texImage2D(GLES20.GL_TEXTURE_2D, 0, b, 0)
        return ids[0]
    }

    private fun free(s: Set) {
        s.textures?.let { GLES20.glDeleteTextures(it.size, it, 0) }
        s.textures = null
    }

    private fun makeBrand(w: Int, h: Int): Bitmap {
        // Пока ничего не играет: свечение фирменных цветов, как во Flutter
        val b = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        GradientDrawable().apply {
            gradientType = GradientDrawable.RADIAL_GRADIENT
            colors = intArrayOf(0xFF2A3266.toInt(), 0xFF151A36.toInt(), CaveyAmbient.BG)
            setGradientCenter(0.35f, 0.2f)
            gradientRadius = max(w, h) * 0.9f
            setBounds(0, 0, w, h)
            draw(Canvas(b))
        }
        return b
    }

    private fun link(vs: String, fs: String): Int {
        fun shader(type: Int, src: String) = GLES20.glCreateShader(type).also {
            GLES20.glShaderSource(it, src)
            GLES20.glCompileShader(it)
        }
        return GLES20.glCreateProgram().also {
            GLES20.glAttachShader(it, shader(GLES20.GL_VERTEX_SHADER, vs))
            GLES20.glAttachShader(it, shader(GLES20.GL_FRAGMENT_SHADER, fs))
            GLES20.glLinkProgram(it)
        }
    }
}


