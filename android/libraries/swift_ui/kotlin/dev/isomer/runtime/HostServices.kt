package dev.isomer.runtime

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors

/**
 * The pure-Kotlin host services the Compose interpreter needs — image loading,
 * the display scale, and openURL — with NO dependency on the native
 * `SwiftUIBridge` (compiled Swift). This is what lets the interpreter
 * (FlatTree + ComposeRenderer/IsoNode) compile and run in the "wasm" delivery
 * cell, where the app carries no Swift.
 *
 * The native compiled-Swift path (NativeBridge) reads and reuses this same
 * image cache and scale; the wasm path (WasmView) sets [appContext]/[density]
 * itself. [onImageLoaded] is the universal "an async image landed, recompose"
 * hook (the GL path points it at `requestRender`; Compose/wasm bump recomposition).
 */
object HostServices {
    /** Logical-points-per-pixel scale, set by the host before start. */
    var density: Float = 1f

    var appContext: Context? = null

    /** Whether the system is set to show less motion ("1" or "0"; empty
     *  before there is a context): Remove animations, in Accessibility, sets
     *  the animators' scale to 0. */
    fun reduceMotion(): String = appContext?.let {
        val scale = android.provider.Settings.Global.getFloat(
            it.contentResolver, android.provider.Settings.Global.ANIMATOR_DURATION_SCALE, 1f)
        if (scale == 0f) "1" else "0"
    } ?: ""

    /** What a wasm guest may ask its host (`hostValue`); empty for none. */
    fun guestValue(key: String): String = if (key == "reduceMotion") reduceMotion() else ""

    /** Fires when an async image finishes loading (recompose / re-render). */
    var onImageLoaded: (() -> Unit)? = null

    /** Whether the system draws the bitmaps (Compose): their textures are
     *  then uploaded as they are decoded, ahead of the first frame that
     *  draws them. The drawn renderer uploads its own from them, and the
     *  system's would only take up as much memory again. */
    @Volatile var systemDrawsBitmaps = true

    // MARK: Images

    private class ImageEntry {
        @Volatile var state = 0 // 0 loading, 1 ready, 2 failed
        @Volatile var bitmap: Bitmap? = null
    }

    private val images = ConcurrentHashMap<String, ImageEntry>()

    /** Loading and decoding happen here, never on the main thread: a few
     *  threads (not one per picture), so a screenful of pictures arriving
     *  at once doesn't starve the main thread of a core. */
    private val loader = Executors.newFixedThreadPool(3) { runnable ->
        Thread(runnable, "isomer-image").apply {
            isDaemon = true
            priority = Thread.NORM_PRIORITY - 1
        }
    }

    /** Encoded bytes handed over by `IsomerImages.register` (by source). */
    private val registered = ConcurrentHashMap<String, ByteArray>()

    private fun imageEntry(source: String, isRemote: Boolean): ImageEntry =
        images.getOrPut(source) {
            ImageEntry().also { created ->
                loader.execute {
                    val bitmap = loadBitmap(source, isRemote)
                    // Start the texture upload now, on the render thread,
                    // rather than at the first frame that draws it.
                    if (systemDrawsBitmaps) bitmap?.prepareToDraw()
                    created.bitmap = bitmap
                    created.state = if (bitmap != null) 1 else 2
                    onImageLoaded?.invoke()
                }
            }
        }

    /** ImageIO's thumbnail: decode `bytes` now, on the calling thread (not
     *  the main one), no larger than `maxPixelSize` on its longest side (0:
     *  whole), upright when `transform` (EXIF orientation); the bitmap is
     *  cached as `source`, ready for the first frame that draws it. */
    fun decodeNow(source: String, bytes: ByteArray, maxPixelSize: Int, transform: Boolean): Bitmap? {
        return try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
            val longest = maxOf(bounds.outWidth, bounds.outHeight)
            var sample = 1
            if (maxPixelSize > 0) while (longest / (sample * 2) >= maxPixelSize) sample *= 2
            var bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size,
                BitmapFactory.Options().apply { inSampleSize = sample }) ?: return null
            val decodedLongest = maxOf(bitmap.width, bitmap.height)
            if (maxPixelSize in 1 until decodedLongest) {
                val scale = maxPixelSize.toFloat() / decodedLongest
                bitmap = Bitmap.createScaledBitmap(bitmap,
                    maxOf(1, (bitmap.width * scale).toInt()), maxOf(1, (bitmap.height * scale).toInt()), true)
            }
            if (transform) {
                // EXIF read from memory is API 24; before it, taken as is.
                val orientation = if (android.os.Build.VERSION.SDK_INT < 24) android.media.ExifInterface.ORIENTATION_NORMAL else try {
                    android.media.ExifInterface(java.io.ByteArrayInputStream(bytes))
                        .getAttributeInt(android.media.ExifInterface.TAG_ORIENTATION, android.media.ExifInterface.ORIENTATION_NORMAL)
                } catch (_: Exception) { android.media.ExifInterface.ORIENTATION_NORMAL }
                val matrix = android.graphics.Matrix()
                when (orientation) {
                    android.media.ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.setScale(-1f, 1f)
                    android.media.ExifInterface.ORIENTATION_ROTATE_180 -> matrix.setRotate(180f)
                    android.media.ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.setScale(1f, -1f)
                    android.media.ExifInterface.ORIENTATION_TRANSPOSE -> { matrix.setRotate(90f); matrix.postScale(-1f, 1f) }
                    android.media.ExifInterface.ORIENTATION_ROTATE_90 -> matrix.setRotate(90f)
                    android.media.ExifInterface.ORIENTATION_TRANSVERSE -> { matrix.setRotate(-90f); matrix.postScale(-1f, 1f) }
                    android.media.ExifInterface.ORIENTATION_ROTATE_270 -> matrix.setRotate(-90f)
                }
                if (!matrix.isIdentity) bitmap = Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
            }
            if (systemDrawsBitmaps) bitmap.prepareToDraw()
            images[source] = ImageEntry().also { it.bitmap = bitmap; it.state = 1 }
            onImageLoaded?.invoke()
            bitmap
        } catch (error: Exception) {
            android.util.Log.w("Isomer", "image decode failed: $source", error)
            null
        }
    }

    /** A picture's encoded bytes for `source` (`IsomerImages.register`):
     *  decoded off the main thread now, so it is ready by the time a row
     *  draws it. Empty bytes forget it. */
    fun registerImageBytes(source: String, bytes: ByteArray) {
        if (bytes.isEmpty()) {
            registered.remove(source)
            images.remove(source)
            return
        }
        registered[source] = bytes
        images.remove(source)
        imageEntry(source, false)
    }

    /** Loading state (0/1/2) and dimensions of a source, kicking off the load. */
    fun imageInfo(source: String, isRemote: Boolean): Triple<Int, Double, Double> {
        val entry = imageEntry(source, isRemote)
        val bitmap = entry.bitmap
        return when {
            entry.state == 1 && bitmap != null ->
                Triple(1, bitmap.width.toDouble(), bitmap.height.toDouble())
            entry.state == 2 -> Triple(2, 0.0, 0.0)
            else -> Triple(0, 0.0, 0.0)
        }
    }

    fun bitmapFor(source: String): Bitmap? = images[source]?.bitmap

    /** Compose renderer: query (and trigger) the shared image cache. */
    fun imageBitmap(source: String, isRemote: Boolean): Bitmap? =
        imageEntry(source, isRemote).bitmap

    /** Decodes encoded bytes no larger than the screen needs: a phone
     *  photo or a desktop screenshot decoded whole is tens of megabytes, and
     *  its texture upload stalls the frame that first draws it. */
    private fun decodeScaled(bytes: ByteArray): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        val metrics = appContext?.resources?.displayMetrics
        val limit = maxOf(metrics?.widthPixels ?: 2048, metrics?.heightPixels ?: 2048)
        var sample = 1
        while (bounds.outWidth / (sample * 2) >= limit || bounds.outHeight / (sample * 2) >= limit) sample *= 2
        return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample })
    }

    private fun loadBitmap(source: String, isRemote: Boolean): Bitmap? {
        return try {
            val handed = registered[source]
            if (handed != null) {
                decodeScaled(handed)
            } else if (source.startsWith("isomer-image://")) {
                // Released, or never handed over.
                null
            } else if (source.startsWith("file://")) {
                // A local file (the image picker's copy, an imported asset).
                decodeScaled(java.io.File(source.removePrefix("file://")).readBytes())
            } else if (source.startsWith("data:")) {
                // data:<mime>;base64,<payload> (the image picker's result).
                val comma = source.indexOf(',')
                if (comma < 0) return null
                val bytes = android.util.Base64.decode(source.substring(comma + 1), android.util.Base64.DEFAULT)
                decodeScaled(bytes)
            } else if (isRemote) {
                val connection = URL(source).openConnection() as HttpURLConnection
                // An identifying User-Agent: tile.openstreetmap.org (the `Map`
                // view's tiles ride this loader) rejects default Java clients
                // (https://operations.osmfoundation.org/policies/tiles/).
                connection.setRequestProperty(
                    "User-Agent",
                    "Isomer/0.1 (+https://github.com/AttilaTheFun/isomer)",
                )
                connection.connectTimeout = 15000
                connection.readTimeout = 15000
                connection.instanceFollowRedirects = true
                connection.inputStream.use { decodeScaled(it.readBytes()) }
            } else {
                val assets = appContext?.assets ?: return null
                for (candidate in listOf(source, "$source.png", "$source.jpg")) {
                    try {
                        assets.open(candidate).use { return BitmapFactory.decodeStream(it) }
                    } catch (_: Exception) {
                        // try next candidate
                    }
                }
                null
            }
        } catch (error: Exception) {
            android.util.Log.w("Isomer", "image load failed: $source", error)
            null
        }
    }

    /** Plain HTTP(S) GET for the wasm cells' fetch DI; null on failure. Call
     *  off the main thread. */
    fun httpGet(url: String): String? {
        return try {
            val connection = URL(url).openConnection() as HttpURLConnection
            connection.connectTimeout = 15000
            connection.readTimeout = 15000
            connection.instanceFollowRedirects = true
            connection.setRequestProperty("User-Agent", "Isomer-Example/1.0")
            if (connection.responseCode in 200..299) {
                connection.inputStream.bufferedReader().use { it.readText() }
            } else {
                null
            }
        } catch (error: Exception) {
            android.util.Log.w("Isomer", "fetch failed: $url", error)
            null
        }
    }

    /**
     * Open a URL in the browser (SwiftUI Link / openURL). The link may be a
     * remote app's, so one Android can't open does nothing: `startActivity`
     * throws for a file's (FileUriExposedException), and where no app takes
     * the address.
     */
    fun openUrl(url: String) {
        val context = appContext ?: return
        val uri = Uri.parse(url)
        val scheme = uri.scheme?.lowercase()
        if (scheme == null || scheme == "file") {
            android.util.Log.w("Isomer", "not opened, not a link: $url")
            return
        }
        val intent = Intent(Intent.ACTION_VIEW, uri)
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        try {
            context.startActivity(intent)
        } catch (error: android.content.ActivityNotFoundException) {
            android.util.Log.w("Isomer", "no app opens $url", error)
        }
    }

    // MARK: Bundled fonts (`Font.custom`)
    //
    // An app's own .ttf/.otf files, in the APK's assets/fonts/
    // (`isomer_android_app(fonts = [...])`). `Font.custom(name, size:)`
    // names one as iOS's does: by its PostScript name ("Karla-Regular"),
    // or its full or family name ("Karla"; a family's Regular face first),
    // read from the font's own `name` table; failing those, by its file's
    // name with or without the extension. Matched without regard to case.
    //
    // An app that already ships its faces as res/font resources doesn't
    // package them twice: [fontResolver] answers its own names first, and a
    // name assets/fonts/ doesn't have is looked up in res/font by its resource
    // name ("Karla-Regular" as karla_regular; API 26 and later).

    /** The host's own fonts, asked before assets/fonts/: the typeface for a
     *  `Font.custom` name (a PostScript name, as on Apple's platforms), or
     *  null for one it doesn't have. Called on any thread. */
    @Volatile var fontResolver: ((String) -> android.graphics.Typeface?)? = null

    /** Lowercased name → asset path, built once from assets/fonts/. */
    @Volatile private var fontIndex: Map<String, String>? = null

    /** Typefaces loaded so far, by asset path. */
    private val bundledTypefaces = ConcurrentHashMap<String, android.graphics.Typeface>()

    /** The app's bundled typeface `Font.custom` names `name`, or null when
     *  it bundles none by that name (the caller falls back to the system's). */
    fun bundledTypeface(name: String): android.graphics.Typeface? {
        if (name.isEmpty()) return null
        fontResolver?.let { resolve -> resolve(name)?.let { return it } }
        val context = appContext ?: return null
        val path = fontIndex(context)[name.lowercase()] ?: return resourceTypeface(context, name)
        bundledTypefaces[path]?.let { return it }
        val typeface = try {
            android.graphics.Typeface.createFromAsset(context.assets, path)
        } catch (_: Exception) {
            return null
        }
        return bundledTypefaces.putIfAbsent(path, typeface) ?: typeface
    }

    /** Typefaces from res/font so far, by resource name ("" for none). */
    private val resourceTypefaces = ConcurrentHashMap<String, Any>()

    /** The res/font resource `name` names, as Android names resources:
     *  lowercased, anything but letters and digits an underscore. */
    private fun resourceTypeface(context: Context, name: String): android.graphics.Typeface? {
        val resource = name.lowercase().map { if (it.isLetterOrDigit()) it else '_' }.joinToString("")
        resourceTypefaces[resource]?.let { return it as? android.graphics.Typeface }
        @Suppress("DiscouragedApi")
        val id = context.resources.getIdentifier(resource, "font", context.packageName)
        // Resources.getFont is API 26's; before it, res/font takes a resolver.
        val typeface = if (id == 0 || android.os.Build.VERSION.SDK_INT < 26) null else try {
            context.resources.getFont(id)
        } catch (_: Exception) {
            null
        }
        resourceTypefaces.putIfAbsent(resource, typeface ?: "")
        return typeface
    }

    private fun fontIndex(context: Context): Map<String, String> {
        fontIndex?.let { return it }
        synchronized(this) {
            fontIndex?.let { return it }
            // name → (rank, path): a stronger kind of name wins a clash.
            val ranked = HashMap<String, Pair<Int, String>>()
            fun put(key: String?, rank: Int, path: String) {
                if (key.isNullOrEmpty()) return
                val lower = key.lowercase()
                val held = ranked[lower]
                if (held == null || held.first < rank) ranked[lower] = rank to path
            }
            val files = try { context.assets.list("fonts") ?: emptyArray() } catch (_: Exception) { emptyArray() }
            for (file in files.sorted()) {
                val lower = file.lowercase()
                if (!lower.endsWith(".ttf") && !lower.endsWith(".otf")) continue
                val path = "fonts/$file"
                put(file, 1, path)
                put(file.substringBeforeLast('.'), 1, path)
                val names = try {
                    context.assets.open(path).use { fontNames(it.readBytes()) }
                } catch (_: Exception) {
                    emptyMap()
                }
                val family = names[16] ?: names[1]
                val style = names[17] ?: names[2]
                put(family, if (style.equals("Regular", ignoreCase = true)) 3 else 2, path)
                put(names[4], 4, path)
                put(names[6], 5, path)
            }
            val index = ranked.mapValues { it.value.second }
            fontIndex = index
            return index
        }
    }

    /** An sfnt font's `name` table: name ID → string (1 family, 2
     *  subfamily, 4 full name, 6 PostScript name, 16/17 the typographic
     *  family/subfamily), Windows' English records first, else the first. */
    private fun fontNames(bytes: ByteArray): Map<Int, String> {
        val b = java.nio.ByteBuffer.wrap(bytes) // big-endian, as sfnt is
        fun u16(at: Int) = b.getShort(at).toInt() and 0xFFFF
        val names = HashMap<Int, String>()
        val preferred = HashSet<Int>()
        val tables = u16(4)
        for (i in 0 until tables) {
            val record = 12 + i * 16
            val tag = String(bytes, record, 4, Charsets.US_ASCII)
            if (tag != "name") continue
            val table = b.getInt(record + 8)
            val count = u16(table + 2)
            val strings = table + u16(table + 4)
            for (j in 0 until count) {
                val r = table + 6 + j * 12
                val platform = u16(r)
                val encoding = u16(r + 2)
                val language = u16(r + 4)
                val id = u16(r + 6)
                if (id !in setOf(1, 2, 4, 6, 16, 17) || id in preferred) continue
                val start = strings + u16(r + 10)
                val length = u16(r + 8)
                if (start + length > bytes.size) continue
                val value = when {
                    platform == 3 || platform == 0 -> String(bytes, start, length, Charsets.UTF_16BE)
                    platform == 1 && encoding == 0 -> String(bytes, start, length, Charsets.ISO_8859_1)
                    else -> continue
                }
                if (platform == 3 && language == 0x409) {
                    names[id] = value
                    preferred.add(id)
                } else if (id !in names) {
                    names[id] = value
                }
            }
        }
        return names
    }

    // MARK: Text measurement + MetalRenderer rasterization
    //
    // Pure-Kotlin (Paint/Canvas), free of Compose and of the compiled path
    // (NativeBridge / AndroidHost), so any self-drawing host can share it.

    const val LINE_HEIGHT = 1.3f
    // Compose lays a default text line out on integral Android font
    // metrics with includeFontPadding off. Use the same metrics for both
    // measurement and rasterization, including the first baseline.
    private val materialMetrics by lazy {
        android.system.Os.getenv("ISO_COMPONENT_STYLE") != "swiftUI"
    }

    private fun lineHeightPx(paint: android.graphics.Paint, design: String?): Float {
        if (!materialMetrics) return paint.textSize * LINE_HEIGHT
        val metrics = paint.fontMetricsInt
        val natural = metrics.descent - metrics.ascent
        // Compose's LineHeightStyleSpan rounds up before distributing
        // extra leading. Keep taller font metrics intact.
        if (design == "materialHeadlineMedium") {
            // With nonlinear font scaling, Compose scales the line in
            // proportion to the resolved type size, not as a separate 36 sp.
            return maxOf(natural.toFloat(), kotlin.math.ceil(paint.textSize * 36f / 28f))
        }
        return natural.toFloat()
    }

    private val measurePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG)

    /** `family` is `Font.custom`'s name: the app's bundled typeface by
     *  that name (else the system's), the system's default without one. */
    /** `base` at `weight` (1–1000): any weight from API 28, bold or not before it. */
    fun weighted(base: android.graphics.Typeface, weight: Int): android.graphics.Typeface =
        if (android.os.Build.VERSION.SDK_INT >= 28) android.graphics.Typeface.create(base, weight.coerceIn(1, 1000), false)
        else android.graphics.Typeface.create(base, if (weight >= 600) android.graphics.Typeface.BOLD else android.graphics.Typeface.NORMAL)

    fun configurePaint(paint: android.graphics.Paint, sizePoints: Float, weight: Int, family: String? = null,
                       design: String? = null) {
        paint.textSize = sizePoints * density
        val base = when {
            !family.isNullOrEmpty() -> bundledTypeface(family) ?: android.graphics.Typeface.create(family, android.graphics.Typeface.NORMAL)
            design == "serif" -> android.graphics.Typeface.SERIF
            design == "monospaced" -> android.graphics.Typeface.MONOSPACE
            else -> android.graphics.Typeface.DEFAULT
        }
        paint.typeface = weighted(base, weight)
        // Material labelLarge adds 0.1 sp. Paint expresses spacing in em.
        // Reset it on the shared measurement paint for subsequent labels.
        paint.letterSpacing = if (design == "materialLabelLarge") 0.1f / sizePoints else 0f
    }

    // Shape with the entire run as context, so kerning at a caret
    // agrees with the text on screen. Swift caches the resulting stops.
    fun caretPositions(text: String, fontSize: Double, weight: Int, family: String, design: String,
                       offsets: List<Int>): List<Double> {
        if (text.isEmpty()) return listOf(0.0)
        configurePaint(measurePaint, fontSize.toFloat(), weight, family, design)
        val rtl = android.text.TextDirectionHeuristics.FIRSTSTRONG_LTR.isRtl(text, 0, text.length)
        fun advance(offset: Int) =
            measurePaint.getRunAdvance(text, 0, text.length, 0, text.length, rtl, offset)
        val right = if (rtl) advance(text.length) else 0f
        return offsets.map {
            val width = advance(it)
            (if (rtl) right - width else width).toDouble() / density
        }
    }

    /** Measure wrapped text; returns {width, height} in logical points.
     *  `wrapWidth` in points, < 0 = unwrapped. */
    fun measureText(text: String, fontSize: Double, weight: Int, wrapWidth: Double, family: String? = null,
                    design: String? = null): DoubleArray {
        configurePaint(measurePaint, fontSize.toFloat(), weight, family, design)
        val wrapPx = if (wrapWidth < 0) null else wrapWidth.toFloat() * density
        val lines = wrapLines(measurePaint, text, wrapPx)
        var maxWidth = 0f
        for (line in lines) {
            maxWidth = maxOf(maxWidth, measurePaint.measureText(line))
        }
        return doubleArrayOf(
            (maxWidth / density).toDouble(),
            lines.size * lineHeightPx(measurePaint, design).toDouble() / density,
        )
    }

    /** Greedy word wrap, mirroring the web renderer's layoutLines(). */
    fun wrapLines(paint: android.graphics.Paint, text: String, wrapWidthPx: Float?): List<String> {
        val lines = mutableListOf<String>()
        for (paragraph in text.split("\n")) {
            if (wrapWidthPx == null || paint.measureText(paragraph) <= wrapWidthPx) {
                lines.add(paragraph)
                continue
            }
            var current = ""
            for (word in paragraph.split(" ")) {
                val candidate = if (current.isEmpty()) word else "$current $word"
                if (paint.measureText(candidate) <= wrapWidthPx || current.isEmpty()) {
                    current = candidate
                } else {
                    lines.add(current)
                    current = word
                }
            }
            lines.add(current)
        }
        return lines
    }

    /** Where each of [wrapLines]' lines starts in the text: each is a piece of
     * it, between them only the spaces and line breaks it was broken at. */
    internal fun lineStarts(text: String, lines: List<String>): IntArray {
        var at = 0
        return IntArray(lines.size) { index ->
            while (at < text.length && !text.startsWith(lines[index], at)) at++
            at.also { at += lines[index].length }
        }
    }

    /** Draws a line with colours of its own as one text, as a TextView does.
     * [colors] are the whole text's: [start, length, r, g, b, a] each, in
     * order; the line starts at [start] in it. */
    private fun drawColoredLine(
        target: android.graphics.Canvas, line: String, start: Int, baseline: Float,
        paint: android.graphics.Paint, colors: List<org.json.JSONArray>,
    ) {
        val styled = android.text.SpannableString(line)
        for (run in colors) {
            val from = maxOf(run.getInt(0) - start, 0)
            val to = minOf(run.getInt(0) + run.getInt(1) - start, line.length)
            if (from >= to) continue
            val color = argbColor(run.getDouble(2), run.getDouble(3), run.getDouble(4), run.getDouble(5))
            styled.setSpan(android.text.style.ForegroundColorSpan(color), from, to,
                android.text.Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        }
        // Wide enough for any line, which wrapLines has broken already.
        val layout = android.text.StaticLayout.Builder
            .obtain(styled, 0, line.length, android.text.TextPaint(paint), 1 shl 20)
            .setTextDirection(android.text.TextDirectionHeuristics.LTR)
            .build()
        target.save()
        target.translate(0f, baseline - layout.getLineBaseline(0))
        layout.draw(target)
        target.restore()
    }

    internal fun argbColor(r: Double, g: Double, b: Double, a: Double): Int {
        fun channel(v: Double) = (v.coerceIn(0.0, 1.0) * 255 + 0.5).toInt()
        return (channel(a) shl 24) or (channel(r) shl 16) or (channel(g) shl 8) or channel(b)
    }

    // Keep the optional Compose vector and tint implementation in the native host.
    interface SymbolRasterizer {
        fun drawPath(name: String, canvas: android.graphics.Canvas): Boolean
        fun drawTinted(target: android.graphics.Canvas, bitmap: Bitmap, tint: Int, alpha: Float, scale: Float)
    }

    /** The MetalRenderer's raster callback: spec JSON in,
     * [w u32 LE][h u32 LE][premultiplied RGBA8...] out (Android bitmaps are
     * premultiplied natively). Kinds mirror MetalRenderer.swift. */
    fun rasterizeSpec(spec: String): ByteArray = rasterizeSpec(spec, null)

    fun rasterizeSpec(spec: String, symbols: SymbolRasterizer?): ByteArray {
        val json = org.json.JSONObject(spec)
        val scale = density
        fun pack(bitmap: Bitmap): ByteArray {
            val buffer = java.nio.ByteBuffer.allocate(8 + bitmap.width * bitmap.height * 4)
                .order(java.nio.ByteOrder.LITTLE_ENDIAN)
            buffer.putInt(bitmap.width)
            buffer.putInt(bitmap.height)
            bitmap.copyPixelsToBuffer(buffer)
            bitmap.recycle()
            return buffer.array()
        }
        // Render through the hardware canvas once per cached raster. This
        // uses the same glyph antialiasing and blending as Android's UI.
        fun hardwarePixels(
            picture: android.graphics.Picture, width: Int, height: Int,
            region: android.graphics.Rect? = null,
        ): ByteArray? {
            picture.endRecording()
            if (android.os.Build.VERSION.SDK_INT < 28) return null
            return try {
                val hardware = Bitmap.createBitmap(picture, width, height, Bitmap.Config.HARDWARE)
                try {
                    hardware.copy(Bitmap.Config.ARGB_8888, false)?.let { pixels ->
                        if (region == null) pack(pixels) else {
                            val tile = Bitmap.createBitmap(
                                pixels, region.left, region.top, region.width(), region.height())
                            if (tile !== pixels) pixels.recycle()
                            pack(tile)
                        }
                    }
                } finally {
                    hardware.recycle()
                }
            } catch (_: RuntimeException) {
                null
            }
        }
        fun canvasBitmap(cssW: Double, cssH: Double): Pair<Bitmap, android.graphics.Canvas> {
            val bitmap = Bitmap.createBitmap(
                maxOf(1, (cssW * scale).toInt()), maxOf(1, (cssH * scale).toInt()),
                Bitmap.Config.ARGB_8888,
            )
            val canvas = android.graphics.Canvas(bitmap)
            canvas.scale(scale, scale)
            return bitmap to canvas
        }
        when (json.getString("kind")) {
            "capsules" -> {
                if (android.os.Build.VERSION.SDK_INT < 28) return byteArrayOf()
                val width = json.getInt("w")
                val height = json.getInt("h")
                val layers = json.getJSONArray("layers")
                // A segment can span a row. Keep the smaller texture budgets
                // for individual buttons and switch groups.
                val maxWidth = when {
                    (0 until layers.length()).any { layers.getJSONObject(it).has("endRadius") } -> 2048
                    layers.length() == 1 && layers.getJSONObject(0).has("radius") -> 1024
                    else -> 256
                }
                if (width !in 1..maxWidth || height !in 1..256) return byteArrayOf()
                // Cache a group of vectors at its final scale. No View or
                // native layout. A disabled group's alpha applies once.
                val picture = android.graphics.Picture()
                val canvas = picture.beginRecording(width, height)
                val paint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG)
                val alpha = json.getDouble("alpha").coerceIn(0.0, 1.0)
                if (alpha < 1) canvas.saveLayerAlpha(null, (alpha * 255 + 0.5).toInt())
                for (i in 0 until layers.length()) {
                    val path = layers.getJSONObject(i)
                    fun color(name: String): Int {
                        val v = path.getJSONArray(name)
                        return argbColor(v.getDouble(0), v.getDouble(1), v.getDouble(2), v.getDouble(3))
                    }
                    val box = path.getJSONArray("box")
                    canvas.save()
                    canvas.translate(box.getDouble(0).toFloat(), box.getDouble(1).toFloat())
                    val w = box.getDouble(2).toFloat()
                    val h = box.getDouble(3).toFloat()
                    val half = minOf(w, h) / 2f
                    val radius = if (path.has("radius")) path.getDouble("radius").toFloat().coerceIn(0f, half) else half
                    fun roundRect(d: Float) {
                        if (!path.has("endRadius")) {
                            canvas.drawRoundRect(d, d, w - d, h - d, radius - d, radius - d, paint)
                            return
                        }
                        fun shape(inset: Float): android.graphics.Path {
                            val left = (path.getDouble("radius").toFloat() - inset).coerceAtLeast(0f)
                            val right = (path.getDouble("endRadius").toFloat() - inset).coerceAtLeast(0f)
                            return android.graphics.Path().apply {
                                addRoundRect(inset, inset, w - inset, h - inset,
                                    floatArrayOf(left, left, right, right, right, right, left, left),
                                    android.graphics.Path.Direction.CCW)
                            }
                        }
                        val outline = shape(0f)
                        // Compose's nonuniform rounded border is the outer
                        // shape minus the inset contour.
                        if (d > 0f) {
                            paint.style = android.graphics.Paint.Style.FILL
                            if (2 * d < half) outline.op(shape(2 * d), android.graphics.Path.Op.DIFFERENCE)
                        }
                        canvas.drawPath(outline, paint)
                    }
                    paint.color = color("fill")
                    paint.style = android.graphics.Paint.Style.FILL
                    if (w == h && radius == half && path.optDouble("endRadius", half.toDouble()).toFloat() == half)
                        canvas.drawCircle(radius, radius, radius, paint)
                    else roundRect(0f)
                    if (path.has("outline")) {
                        paint.color = color("outline")
                        paint.style = android.graphics.Paint.Style.STROKE
                        paint.strokeWidth = path.getInt("border").toFloat()
                        roundRect(paint.strokeWidth / 2)
                    }
                    canvas.restore()
                }
                if (alpha < 1) canvas.restore()
                return hardwarePixels(picture, width, height) ?: byteArrayOf()
            }
            "symbol" -> {
                val rasterizer = symbols ?: return byteArrayOf()
                val width = (json.getDouble("w") * scale + .5).toInt()
                val height = (json.getDouble("h") * scale + .5).toInt()
                if (width !in 1..1024 || height !in 1..1024) return byteArrayOf()
                // A single-color filled Material vector uses Alpha8 coverage.
                // The existing multistroke symbols keep their RGBA cache.
                val name = json.getString("name")
                val format = if (name == "material.check") Bitmap.Config.ALPHA_8 else Bitmap.Config.ARGB_8888
                val bitmap = Bitmap.createBitmap(width, height, format)
                val canvas = android.graphics.Canvas(bitmap)
                canvas.scale(width / 24f, height / 24f)
                if (!rasterizer.drawPath(name, canvas)) {
                    bitmap.recycle()
                    return byteArrayOf()
                }
                val v = json.getJSONArray("tint")
                val tint = argbColor(v.getDouble(0), v.getDouble(1), v.getDouble(2), v.getDouble(3))
                // Draw only the cached path through the same image primitive
                // as Compose. A small scratch tile keeps hardware sampling
                // and tint precision consistent with an on-screen canvas.
                // Only the symbol's own pixels go to the GPU texture.
                val phase = json.optInt("phase")
                val x = (phase shr 3).coerceIn(0, 2048 - width)
                val y = phase and 7
                val w = maxOf(256, width + x, json.optInt("canvasWidth").coerceIn(0, 2048))
                // The full-width selection mark only needs its own scanlines
                // and the y offset, rounded up to a complete dither period.
                val h = if (format == Bitmap.Config.ALPHA_8) ((height + y + 7) / 8) * 8 else maxOf(256, height + y)
                val picture = android.graphics.Picture()
                val target = picture.beginRecording(w, h)
                target.translate(x.toFloat(), y.toFloat())
                // ModulateAlpha applies the node opacity to each image draw.
                // An intermediate layer would quantize the tinted edges again.
                // The layer uses the truncated alpha byte. Passing the raw
                // Float to DrawScope instead would round up in AndroidPaint.
                val alpha = (json.optDouble("alpha", 1.0).coerceIn(0.0, 1.0) * 255).toInt() / 255f
                rasterizer.drawTinted(target, bitmap, tint, alpha, scale)
                val result = hardwarePixels(picture, w, h, android.graphics.Rect(x, y, x + width, y + height))
                bitmap.recycle()
                return result ?: byteArrayOf()
            }
            "text" -> {
                val text = json.getString("text")
                val size = json.getDouble("size").toFloat()
                val weight = json.getInt("weight")
                val wrap = json.getDouble("wrap").toFloat()
                // configurePaint scales textSize by density: the paint
                // measures and draws in DEVICE PIXELS (no canvas scale).
                val paint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG)
                val design = json.optString("design")
                configurePaint(paint, size, weight, json.optString("family"), design)
                paint.color = argbColor(json.getDouble("r"), json.getDouble("g"), json.getDouble("b"), json.getDouble("a"))
                // +1px epsilon: the wrap width is usually the measured
                // width itself; density rounding must not re-wrap it.
                val lines = wrapLines(paint, text, if (wrap > 0) wrap * scale + 1f else null)
                var maxWidthPx = 1f
                for (line in lines) maxWidthPx = maxOf(maxWidthPx, paint.measureText(line))
                val lineHeightPx = lineHeightPx(paint, design)
                val width = maxOf(1, maxWidthPx.toInt() + 1)
                val height = maxOf(1, (lines.size * lineHeightPx).toInt())
                val baseline = if (materialMetrics) {
                    val metrics = paint.fontMetricsInt
                    val extra = lineHeightPx.toInt() - (metrics.descent - metrics.ascent)
                    // Center the ink within the line. Compose puts an odd
                    // pixel of extra leading below the baseline.
                    (-metrics.ascent + extra / 2).toFloat()
                } else {
                    val metrics = paint.fontMetrics
                    (lineHeightPx - metrics.ascent - metrics.descent) / 2
                }
                val runs = json.optJSONArray("colors")
                val colors = List(runs?.length() ?: 0) { runs!!.getJSONArray(it) }
                val starts = if (colors.isEmpty()) null else lineStarts(text, lines)
                fun paintLines(target: android.graphics.Canvas) {
                    json.optJSONArray("background")?.let {
                        target.drawColor(argbColor(it.getDouble(0), it.getDouble(1), it.getDouble(2), 1.0))
                    }
                    var next = 0
                    lines.forEachIndexed { index, line ->
                        val y = baseline + index * lineHeightPx
                        val start = starts?.get(index) ?: 0
                        while (next < colors.size && colors[next].getInt(0) + colors[next].getInt(1) <= start) next++
                        var end = next
                        while (end < colors.size && colors[end].getInt(0) < start + line.length) end++
                        if (starts != null && end > next) {
                            drawColoredLine(target, line, start, y, paint, colors.subList(next, end))
                        } else {
                            target.drawText(line, 0f, y, paint)
                        }
                    }
                }
                if (materialMetrics && android.os.Build.VERSION.SDK_INT >= 28 && maxOf(width, height) <= 4096) {
                    val picture = android.graphics.Picture()
                    paintLines(picture.beginRecording(width, height))
                    hardwarePixels(picture, width, height)?.let { return it }
                }
                val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                paintLines(android.graphics.Canvas(bitmap))
                return pack(bitmap)
            }
            "gradient" -> {
                val w = json.getDouble("w")
                val h = json.getDouble("h")
                val radius = minOf(json.getDouble("radius"), w / 2, h / 2).toFloat()
                val (bitmap, canvas) = canvasBitmap(w, h)
                val paint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG)
                paint.shader = gradientShader(json.getJSONObject("gradient"), w.toFloat(), h.toFloat())
                val path = android.graphics.Path()
                path.addRoundRect(0f, 0f, w.toFloat(), h.toFloat(), radius, radius, android.graphics.Path.Direction.CW)
                canvas.drawPath(path, paint)
                return pack(bitmap)
            }
            "shadow" -> {
                val w = json.getDouble("w")
                val h = json.getDouble("h")
                val blur = json.getDouble("blur").toFloat()
                val radius = minOf(json.getDouble("corner"), w / 2, h / 2).toFloat()
                val pad = blur * 2
                val (bitmap, canvas) = canvasBitmap(w + pad * 2, h + pad * 2)
                val paint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG)
                paint.color = argbColor(json.getDouble("r"), json.getDouble("g"), json.getDouble("b"), json.getDouble("a"))
                if (blur > 0) {
                    paint.maskFilter = android.graphics.BlurMaskFilter(
                        blur * scale, android.graphics.BlurMaskFilter.Blur.NORMAL)
                }
                val path = android.graphics.Path()
                path.addRoundRect(pad, pad, pad + w.toFloat(), pad + h.toFloat(), radius, radius, android.graphics.Path.Direction.CW)
                canvas.drawPath(path, paint)
                return pack(bitmap)
            }
            "image" -> {
                val src = json.getString("source")
                val remote = json.getBoolean("remote")
                val (state, _, _) = imageInfo(src, remote)
                val source = bitmapFor(src) ?: return ByteArray(0)
                if (state != 1) return ByteArray(0)
                val buffer = java.nio.ByteBuffer.allocate(8 + source.width * source.height * 4)
                    .order(java.nio.ByteOrder.LITTLE_ENDIAN)
                buffer.putInt(source.width)
                buffer.putInt(source.height)
                val copy = source.copy(Bitmap.Config.ARGB_8888, false) ?: return ByteArray(0)
                copy.copyPixelsToBuffer(buffer)
                copy.recycle()
                return buffer.array()
            }
        }
        return ByteArray(0)
    }
}

/** A colour in Oklab (https://bottosson.github.io/posts/oklab/): its L, a and b times its alpha, and its alpha. */
private fun oklab(color: Int): DoubleArray {
    fun linear(shift: Int): Double {
        val c = (color shr shift and 0xff) / 255.0
        return if (c <= 0.04045) c / 12.92 else Math.pow((c + 0.055) / 1.055, 2.4)
    }
    val r = linear(16)
    val g = linear(8)
    val b = linear(0)
    val l = Math.cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
    val m = Math.cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
    val s = Math.cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
    val alpha = (color ushr 24) / 255.0
    return doubleArrayOf(
        (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s) * alpha,
        (1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s) * alpha,
        (0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s) * alpha,
        alpha,
    )
}

/** Back to sRGB, 8 bits a channel. */
private fun sRGB(lab: DoubleArray): Int {
    val alpha = lab[3]
    if (alpha <= 0.0) return 0
    val (x, a, b) = DoubleArray(3) { lab[it] / alpha }
    fun cube(v: Double) = v * v * v
    val l = cube(x + 0.3963377774 * a + 0.2158037573 * b)
    val m = cube(x - 0.1055613458 * a - 0.0638541728 * b)
    val s = cube(x - 0.0894841775 * a - 1.2914855480 * b)
    fun byte(c: Double) = Math.round(255 * c.coerceIn(0.0, 1.0)).toInt()
    fun encoded(c: Double) = byte(if (c <= 0.0031308) 12.92 * c else 1.055 * Math.pow(c, 1 / 2.4) - 0.055)
    return (byte(alpha) shl 24) or
        (encoded(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s) shl 16) or
        (encoded(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s) shl 8) or
        encoded(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s)
}

/**
 * A gradient's stops with those between them added, where the colours mix in
 * Oklab (each times its alpha first). Android's shaders mix in sRGB alone:
 * each stretch is halved until its middle is within a level of theirs, which
 * takes a few stops, and some 25 where a channel starts from nothing.
 */
private fun oklabStops(colors: IntArray, places: FloatArray): Pair<IntArray, FloatArray> {
    val between = ArrayList<Int>()
    val at = ArrayList<Float>()
    fun halve(from: DoubleArray, to: DoubleArray, first: Int, last: Int, start: Float, end: Float, depth: Int) {
        val middle = DoubleArray(4) { (from[it] + to[it]) / 2 }
        val color = sRGB(middle)
        if (depth >= 2 && (depth >= 8 || nearMiddle(color, first, last))) return
        val place = (start + end) / 2
        halve(from, middle, first, color, start, place, depth + 1)
        between += color
        at += place
        halve(middle, to, color, last, place, end, depth + 1)
    }
    for (i in colors.indices) {
        if (i > 0 && colors[i] != colors[i - 1] && places[i] > places[i - 1]) {
            halve(oklab(colors[i - 1]), oklab(colors[i]), colors[i - 1], colors[i], places[i - 1], places[i], 0)
        }
        between += colors[i]
        at += places[i]
    }
    return between.toIntArray() to at.toFloatArray()
}

/** Whether `color` is within a level of halfway between two in sRGB, each times its alpha. */
private fun nearMiddle(color: Int, first: Int, last: Int): Boolean {
    fun part(c: Int, shift: Int) = if (shift == 24) (c ushr 24).toDouble() else (c shr shift and 0xff) * (c ushr 24) / 255.0
    return intArrayOf(0, 8, 16, 24).all { Math.abs(part(color, it) - (part(first, it) + part(last, it)) / 2) <= 1.0 }
}

/**
 * A serialized gradient paint over a box of `w` by `h`, whose points are
 * `scale` of its units; null for a solid one. Compose draws with it too
 * (ComposeRenderer's gradientBrush), its colours mixed in Oklab
 * (`perceptual`), as SwiftUI's are unless told otherwise.
 */
internal fun gradientShader(
    spec: org.json.JSONObject, w: Float, h: Float, scale: Float = 1f, perceptual: Boolean = false,
): android.graphics.Shader? {
    val stopsArray = spec.getJSONArray("stops")
    var colors = IntArray(stopsArray.length())
    var locs = FloatArray(stopsArray.length())
    for (i in 0 until stopsArray.length()) {
        val stop = stopsArray.getJSONObject(i)
        val c = stop.getJSONArray("c")
        colors[i] = HostServices.argbColor(c.getDouble(0), c.getDouble(1), c.getDouble(2), c.getDouble(3))
        locs[i] = stop.getDouble("l").toFloat()
    }
    if (colors.size < 2) return null
    if (perceptual) oklabStops(colors, locs).let { (between, places) -> colors = between; locs = places }
    val clamp = android.graphics.Shader.TileMode.CLAMP
    fun point(key: String): Pair<Float, Float> =
        spec.getJSONArray(key).let { it.getDouble(0).toFloat() * w to it.getDouble(1).toFloat() * h }
    return when (spec.getString("kind")) {
        "linear" -> {
            val (x0, y0) = point("p0")
            val (x1, y1) = point("p1")
            android.graphics.LinearGradient(x0, y0, x1, y1, colors, locs, clamp)
        }
        "radial" -> {
            val (cx, cy) = point("c")
            // Elliptical ("ell": its radii fractions of the bounds): a
            // circle as wide as the bounds' radius, squashed to their
            // proportions. Android's starts at the center, so the stops
            // move out by the start radius's share.
            val ell = spec.optJSONArray("ell")
            val start = if (ell != null) ell.getDouble(0).toFloat() * w else spec.optDouble("sr", 0.0).toFloat() * scale
            val end = maxOf(if (ell != null) ell.getDouble(1).toFloat() * w else spec.getDouble("er").toFloat() * scale, 0.01f)
            val inner = (start / end).coerceIn(0f, 1f)
            val moved = FloatArray(locs.size) { inner + locs[it] * (1 - inner) }
            android.graphics.RadialGradient(cx, cy, end, colors, moved, clamp).apply {
                if (ell != null && w > 0f) setLocalMatrix(android.graphics.Matrix().apply { setScale(1f, h / w, cx, cy) })
            }
        }
        "angular" -> {
            val (cx, cy) = point("c")
            val turn = 2 * Math.PI
            val from = spec.optDouble("a0", 0.0)
            val turns = ((spec.optDouble("a1", from + turn) - from) / turn).toFloat()
            // Android's goes once round from the trailing edge. One that
            // spans less of the circle has its last colour, then its first,
            // each over half of what is left.
            val partial = turns > 0f && turns < 0.9999f
            val shades = if (partial) colors + colors.last() + colors.first() else colors
            val places = if (partial) {
                val half = (1 + turns) / 2
                FloatArray(locs.size) { locs[it] * turns } + half + half
            } else locs
            android.graphics.SweepGradient(cx, cy, shades, places).apply {
                setLocalMatrix(android.graphics.Matrix().apply { setRotate(Math.toDegrees(from).toFloat(), cx, cy) })
            }
        }
        else -> null
    }
}
