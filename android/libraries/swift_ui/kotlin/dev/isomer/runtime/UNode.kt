package dev.isomer.runtime

import androidx.compose.runtime.Stable
import androidx.compose.runtime.mutableFloatStateOf
import org.json.JSONArray
import org.json.JSONObject

/**
 * A retained render-tree node: its own attributes ([attrs], decoded once from
 * the wire into typed fields) and its retained children.
 *
 * Identity is the contract Compose skips on: a node that did not change keeps
 * its [UNode] instance across patches (FlatTree.applyPatch copies only the
 * path to a change), so `IsoNode(n, ...)` skips every subtree whose node is
 * the same instance. A node is never changed after it is made, with one
 * exception: its [layer], the drawn transform and opacity (`.offset`,
 * `.scaleEffect`, `.rotationEffect`, `.opacity`), which a patch that changes
 * only those writes in place. The renderer reads the layer in a
 * `graphicsLayer {}` block, so such a frame is a draw-phase change: no
 * composition, no layout. (Hence [Stable], not Immutable.)
 */
@Stable
class UNode internal constructor(
    val attrs: NodeAttrs,
    val children: List<UNode>,
    /** The drawn transform and opacity, for a node that has any (null for
     *  most): shared with the copies of this node the patch makes on the way
     *  to a change below it, since it is the live value. */
    val layer: NodeLayer?,
) {
    constructor(attrs: NodeAttrs, children: List<UNode>) :
        this(attrs, children, if (attrs.layerMask != 0) NodeLayer(attrs) else null)

    /** The same node with other children: the layer goes with it. */
    internal fun withChildren(children: List<UNode>) = UNode(attrs, children, layer)

    /** A GeometryReader is this node or in its content (not in a
     *  `.background`/`.overlay` layer): it takes all the space it is
     *  offered, so this node does too, as in SwiftUI. */
    val holdsReader: Boolean by lazy(LazyThreadSafetyMode.NONE) {
        attrs.params.str("geo").isNotEmpty() ||
            children.any { it.attrs.params.str("layer").isEmpty() && it.holdsReader }
    }

    /** How large the node is whatever its room, in points: a frame's own
     *  size, and a stack's, a padding's or a background's of the frames in
     *  it. (SwiftUI's stacks are never smaller than that; the first frame of
     *  a size around one that is longer says, by its alignment, over which
     *  edge it goes.) Null for what gives way, a word or a resizable picture,
     *  and for a picture of its own size, which only its layout knows. */
    internal val rigid: RigidSize? by lazy(LazyThreadSafetyMode.NONE) {
        val p = attrs.params
        var w = 0.0
        var h = 0.0
        // (Sized by what is around them: a GeometryReader, a `.position`, a
        // row of a list, a screen with a bar; and by its own layout a Grid.
        // Of a `ViewThatFits` only one is drawn.)
        if ((attrs.kind == "box" || attrs.kind == "stack") && NOT_RIGID.none(p::has)) {
            val content = children.filter { !it.attrs.params.has("layer") }
            val along = if (attrs.kind == "stack") attrs.axis else ""
            for (c in content) {
                val of = c.rigid ?: continue
                w = if (along == "h") w + of.width else maxOf(w, of.width)
                h = if (along == "v") h + of.height else maxOf(h, of.height)
            }
            val gaps = (attrs.spacing ?: 8.0) * (content.size - 1)
            if (along == "h" && w > 0) w += gaps
            if (along == "v" && h > 0) h += gaps
            attrs.padding?.let {
                if (w > 0) w += it[1] + it[3]
                if (h > 0) h += it[0] + it[2]
            }
            p.str("maxW").toDoubleOrNull()?.let { w = minOf(w, it) }
            p.str("maxH").toDoubleOrNull()?.let { h = minOf(h, it) }
        }
        // (Its own minimum is its own, whatever it is.)
        p.str("minW").toDoubleOrNull()?.let { w = maxOf(w, it) }
        p.str("minH").toDoubleOrNull()?.let { h = maxOf(h, it) }
        attrs.width?.let { w = it }
        attrs.height?.let { h = it }
        if (w > 0 || h > 0) RigidSize(w, h) else null
    }

    // Identity is the node's equality (the default): mutableStateOf's
    // structural policy then sees an unchanged root as unchanged.
}

/** See [UNode.rigid]; 0 where the node gives way. */
internal class RigidSize(val width: Double, val height: Double)

private val NOT_RIGID = listOf("geo", "posX", "cell", "inset", "grid", "gridRow", "fits", "spanKeys")

/** The live values of a node's drawn transform and opacity, read in the
 *  draw phase (`graphicsLayer {}`), written by a patch that changes nothing
 *  else about the node. Unset values are the identity (0, 1). */
@Stable
class NodeLayer internal constructor(attrs: NodeAttrs) {
    private val offsetXState = mutableFloatStateOf(0f)
    private val offsetYState = mutableFloatStateOf(0f)
    private val scaleState = mutableFloatStateOf(1f)
    private val rotationState = mutableFloatStateOf(0f)
    private val opacityState = mutableFloatStateOf(1f)

    init { set(attrs) }

    /** Points. */
    val offsetX: Float get() = offsetXState.floatValue
    val offsetY: Float get() = offsetYState.floatValue
    val scale: Float get() = scaleState.floatValue
    /** Radians, clockwise. */
    val rotation: Float get() = rotationState.floatValue
    val opacity: Float get() = opacityState.floatValue

    /** Whether [attrs]' transform and opacity are the ones shown. */
    internal fun matches(attrs: NodeAttrs): Boolean =
        offsetX == (attrs.wireOffsetX ?: 0.0).toFloat() && offsetY == (attrs.wireOffsetY ?: 0.0).toFloat() &&
            scale == (attrs.wireScale ?: 1.0).toFloat() && rotation == (attrs.wireRotation ?: 0.0).toFloat() &&
            opacity == (attrs.wireOpacity ?: 1.0).toFloat()

    internal fun set(attrs: NodeAttrs) {
        offsetXState.floatValue = (attrs.wireOffsetX ?: 0.0).toFloat()
        offsetYState.floatValue = (attrs.wireOffsetY ?: 0.0).toFloat()
        scaleState.floatValue = (attrs.wireScale ?: 1.0).toFloat()
        rotationState.floatValue = (attrs.wireRotation ?: 0.0).toFloat()
        opacityState.floatValue = (attrs.wireOpacity ?: 1.0).toFloat()
    }
}

/**
 * A node's `params` (tree.proto's repeated KV): strings by name, a value sent
 * twice the last one. Small and flat: two arrays and the keys' hashes,
 * searched in order (a node has a handful; a navigation stack's few dozen).
 */
@Stable
class Params private constructor(
    private val keys: Array<String>,
    private val values: Array<String>,
    private val hashes: IntArray,
) {
    val size: Int get() = keys.size
    fun isEmpty() = keys.isEmpty()

    private fun indexOf(key: String): Int {
        val hash = key.hashCode()
        for (i in hashes.indices) if (hashes[i] == hash && keys[i] == key) return i
        return -1
    }

    fun has(key: String): Boolean = indexOf(key) >= 0

    operator fun get(key: String): String? {
        val i = indexOf(key)
        return if (i < 0) null else values[i]
    }

    /** The value, or [fallback] when there is none (JSONObject.optString's). */
    fun str(key: String, fallback: String = ""): String {
        val i = indexOf(key)
        return if (i < 0) fallback else values[i]
    }

    val names: List<String> get() = keys.asList()

    /** These params with [remove] gone and [put] set. */
    fun with(put: Map<String, String> = emptyMap(), remove: Collection<String> = emptyList()): Params {
        val b = Builder()
        for (i in keys.indices) if (keys[i] !in remove && keys[i] !in put) b.put(keys[i], values[i])
        for ((k, v) in put) b.put(k, v)
        return b.build()
    }

    fun toJson(): JSONObject = JSONObject().also { j -> for (i in keys.indices) j.put(keys[i], values[i]) }

    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is Params || other.keys.size != keys.size) return false
        for (i in keys.indices) if (keys[i] != other.keys[i] || values[i] != other.values[i]) return false
        return true
    }

    override fun hashCode(): Int = keys.contentHashCode() * 31 + values.contentHashCode()

    override fun toString(): String = keys.indices.joinToString(" ") { "${keys[it]}=${values[it].take(30)}" }

    class Builder {
        private val keys = ArrayList<String>(4)
        private val values = ArrayList<String>(4)

        fun put(key: String, value: String): Builder {
            val at = keys.indexOf(key)
            if (at >= 0) values[at] = value else { keys.add(key); values.add(value) }
            return this
        }

        fun build(): Params = if (keys.isEmpty()) EMPTY else Params(
            keys.toTypedArray(), values.toTypedArray(), IntArray(keys.size) { keys[it].hashCode() })
    }

    companion object {
        val EMPTY = Params(emptyArray(), emptyArray(), IntArray(0))
        fun of(vararg pairs: Pair<String, String>): Params {
            val b = Builder()
            for ((k, v) in pairs) b.put(k, v)
            return b.build()
        }
    }
}

/**
 * A node's own attributes (tree.proto's `Node` but its children), decoded
 * once. Absent optional fields are null (or "" / false for the strings and
 * flags the renderer reads that way). Immutable once FlatTree has made it.
 *
 * The drawn transform and opacity are here as the wire sent them
 * (`wire…`), but the renderer reads them from the node's [NodeLayer]: a
 * patch that changes only them updates the layer and keeps these.
 */
class NodeAttrs internal constructor() {
    var kind: String = "box"; internal set
    /** The string value (field 2); a numeric value (3) wins over it, as
     *  the former JSON's single "v" did. */
    var v: String? = null; internal set
    var num: Double? = null; internal set
    var id: String = ""; internal set
    var size: Double? = null; internal set
    var weight: Int? = null; internal set
    /** Colours as sent: r, g, b, a (0 where unsent). */
    var color: FloatArray? = null; internal set
    var lines: Int? = null; internal set
    var shape: String = ""; internal set
    var fill: FloatArray? = null; internal set
    var stroke: FloatArray? = null; internal set
    var strokeWidth: Double? = null; internal set
    var axis: String = ""; internal set
    var spacing: Double? = null; internal set
    var min: Double? = null; internal set
    var src: String = ""; internal set
    var remote: Boolean = false; internal set
    var resizable: Boolean = false; internal set
    var fit: Boolean = false; internal set
    var placeholder: String = ""; internal set
    var edit: String = ""; internal set
    var view: String = ""; internal set
    var options: List<String>? = null; internal set
    private var transformModifiers = 0
    var params: Params = Params.EMPTY
        internal set(value) {
            field = value
            transformModifiers = GestureLayers.modifiers(value.str("fx"))
        }
    var growW: Boolean = false; internal set
    var growH: Boolean = false; internal set
    var alignH: String = ""; internal set
    var alignV: String = ""; internal set
    /** The shadow's radius, when the node has a shadow. */
    var shadowRadius: Double? = null; internal set
    var shadowColor: FloatArray? = null; internal set
    var shadowX: Double = 0.0; internal set
    var shadowY: Double = 0.0; internal set
    /** top, leading, bottom, trailing. */
    var padding: DoubleArray? = null; internal set
    var width: Double? = null; internal set
    var height: Double? = null; internal set
    var expandW: Boolean = false; internal set
    var expandH: Boolean = false; internal set
    var radius: Double? = null; internal set
    var bg: FloatArray? = null; internal set
    var gradient: String = ""; internal set
    var tap: String = ""; internal set
    var feedback: Int? = null; internal set
    var style: String = ""; internal set
    var title: String = ""; internal set
    var message: String = ""; internal set
    var dismiss: String = ""; internal set
    var drag: String = ""; internal set
    var key: String = ""; internal set

    // The drawn transform and opacity as sent (read them from UNode.layer).
    var wireOffsetX: Double? = null; internal set
    var wireOffsetY: Double? = null; internal set
    var wireScale: Double? = null; internal set
    /** `.rotationEffect`, radians (the "rotation" param on the wire). */
    var wireRotation: Double? = null; internal set
    var wireOpacity: Double? = null; internal set

    /** The string value as the former JSON's optString("v") read it. */
    val vText: String get() = num?.toString() ?: v ?: ""
    fun hasV(): Boolean = v != null || num != null
    /** The numeric value as optDouble("v", [fallback]) read it. */
    fun vNumber(fallback: Double): Double = num ?: v?.toDoubleOrNull() ?: fallback

    /** Which of the drawn transform and opacity the node has: what its
     *  modifiers' shape depends on. */
    val layerMask: Int get() =
        GestureLayers.mask(transformModifiers, wireOffsetX, wireOffsetY, wireScale, wireRotation) or
            (if (wireOpacity != null) MASK_OPACITY else 0)

    fun hasTransform(): Boolean = layerMask and (MASK_OFFSET_X or MASK_OFFSET_Y or MASK_SCALE or MASK_ROTATION) != 0
    fun hasOpacity(): Boolean = wireOpacity != null

    /** The gradient paint, parsed once (the "gradient" JSON). */
    internal val gradientSpec: JSONObject? by lazy(LazyThreadSafetyMode.NONE) {
        if (gradient.isEmpty()) null else try { JSONObject(gradient) } catch (_: Exception) { null }
    }

    /** The same attributes, but for the drawn transform and opacity. */
    fun sameExceptLayer(o: NodeAttrs): Boolean =
        kind == o.kind && v == o.v && num == o.num && id == o.id && size == o.size && weight == o.weight &&
            color.contentEquals(o.color) && lines == o.lines && shape == o.shape && fill.contentEquals(o.fill) &&
            stroke.contentEquals(o.stroke) && strokeWidth == o.strokeWidth && axis == o.axis &&
            spacing == o.spacing && min == o.min && src == o.src && remote == o.remote &&
            resizable == o.resizable && fit == o.fit && placeholder == o.placeholder && edit == o.edit &&
            view == o.view && options == o.options && params == o.params && growW == o.growW &&
            growH == o.growH && alignH == o.alignH && alignV == o.alignV && shadowRadius == o.shadowRadius &&
            shadowColor.contentEquals(o.shadowColor) && shadowX == o.shadowX && shadowY == o.shadowY &&
            padding.contentEquals(o.padding) && width == o.width && height == o.height &&
            expandW == o.expandW && expandH == o.expandH && radius == o.radius && bg.contentEquals(o.bg) &&
            gradient == o.gradient && tap == o.tap && feedback == o.feedback && style == o.style &&
            title == o.title && message == o.message && dismiss == o.dismiss && drag == o.drag && key == o.key

    fun sameLayer(o: NodeAttrs): Boolean =
        wireOffsetX == o.wireOffsetX && wireOffsetY == o.wireOffsetY && wireScale == o.wireScale &&
            wireRotation == o.wireRotation && wireOpacity == o.wireOpacity

    /** A copy to change (synthetic nodes the renderer draws: a bar, a
     *  popup's unmoved view). */
    internal fun copy(change: NodeAttrs.() -> Unit = {}): NodeAttrs {
        val c = NodeAttrs()
        c.kind = kind; c.v = v; c.num = num; c.id = id; c.size = size; c.weight = weight; c.color = color
        c.lines = lines; c.shape = shape; c.fill = fill; c.stroke = stroke; c.strokeWidth = strokeWidth
        c.axis = axis; c.spacing = spacing; c.min = min; c.src = src; c.remote = remote
        c.resizable = resizable; c.fit = fit; c.placeholder = placeholder; c.edit = edit; c.view = view
        c.options = options; c.params = params; c.growW = growW; c.growH = growH; c.alignH = alignH
        c.alignV = alignV; c.shadowRadius = shadowRadius; c.shadowColor = shadowColor; c.shadowX = shadowX
        c.shadowY = shadowY; c.padding = padding; c.width = width; c.height = height; c.expandW = expandW
        c.expandH = expandH; c.radius = radius; c.bg = bg; c.gradient = gradient; c.tap = tap
        c.feedback = feedback; c.style = style; c.title = title; c.message = message; c.dismiss = dismiss
        c.drag = drag; c.key = key; c.wireOffsetX = wireOffsetX; c.wireOffsetY = wireOffsetY
        c.wireScale = wireScale; c.wireRotation = wireRotation; c.wireOpacity = wireOpacity
        c.change()
        return c
    }

    /** The node as the JSON object the renderer once read (for an app's
     *  host-view factory, AppHostViews, whose API takes one, and the debug
     *  dump). */
    fun toJson(): JSONObject {
        val n = JSONObject()
        fun rgba(c: FloatArray) = JSONArray().apply { c.forEach { put(it.toDouble()) } }
        n.put("k", kind)
        if (num != null) n.put("v", num) else v?.let { n.put("v", it) }
        if (id.isNotEmpty()) n.put("id", id)
        size?.let { n.put("size", it) }
        weight?.let { n.put("weight", it) }
        color?.let { n.put("color", rgba(it)) }
        lines?.let { n.put("lines", it) }
        if (shape.isNotEmpty()) n.put("shape", shape)
        fill?.let { n.put("fill", rgba(it)) }
        stroke?.let { n.put("stroke", rgba(it)) }
        strokeWidth?.let { n.put("strokeWidth", it) }
        if (axis.isNotEmpty()) n.put("axis", axis)
        spacing?.let { n.put("spacing", it) }
        min?.let { n.put("min", it) }
        if (src.isNotEmpty()) n.put("src", src)
        if (remote) n.put("remote", true)
        if (resizable) n.put("resizable", true)
        if (fit) n.put("fit", true)
        if (placeholder.isNotEmpty()) n.put("placeholder", placeholder)
        if (edit.isNotEmpty()) n.put("edit", edit)
        if (view.isNotEmpty()) n.put("view", view)
        options?.let { n.put("options", JSONArray(it)) }
        if (!params.isEmpty() || wireRotation != null) {
            val p = params.toJson()
            wireRotation?.let { p.put("rotation", it.toString()) }
            n.put("params", p)
        }
        if (growW) n.put("growW", true)
        if (growH) n.put("growH", true)
        if (alignH.isNotEmpty()) n.put("alignH", alignH)
        if (alignV.isNotEmpty()) n.put("alignV", alignV)
        shadowRadius?.let {
            n.put("shadow", JSONObject().put("color", rgba(shadowColor ?: FloatArray(4)))
                .put("radius", it).put("x", shadowX).put("y", shadowY))
        }
        padding?.let { p -> n.put("padding", JSONArray().apply { p.forEach { put(it) } }) }
        width?.let { n.put("width", it) }
        height?.let { n.put("height", it) }
        if (expandW) n.put("expandW", true)
        if (expandH) n.put("expandH", true)
        radius?.let { n.put("radius", it) }
        wireOpacity?.let { n.put("opacity", it) }
        bg?.let { n.put("bg", rgba(it)) }
        if (gradient.isNotEmpty()) n.put("gradient", gradient)
        if (tap.isNotEmpty()) n.put("tap", tap)
        feedback?.let { n.put("feedback", it) }
        if (style.isNotEmpty()) n.put("style", style)
        if (title.isNotEmpty()) n.put("title", title)
        if (message.isNotEmpty()) n.put("message", message)
        if (dismiss.isNotEmpty()) n.put("dismiss", dismiss)
        wireOffsetX?.let { n.put("offsetX", it) }
        wireOffsetY?.let { n.put("offsetY", it) }
        wireScale?.let { n.put("scale", it) }
        if (drag.isNotEmpty()) n.put("drag", drag)
        if (key.isNotEmpty()) n.put("key", key)
        return n
    }

    companion object {
        const val MASK_OFFSET_X = GestureLayers.X
        const val MASK_OFFSET_Y = GestureLayers.Y
        const val MASK_SCALE = GestureLayers.SCALE
        const val MASK_ROTATION = GestureLayers.ROTATION
        const val MASK_OPACITY = 16

        /** A node the renderer makes itself. */
        internal fun of(kind: String, change: NodeAttrs.() -> Unit = {}) = NodeAttrs().also { it.kind = kind; it.change() }
    }
}

/** Debug counters for the apply path and the renderer (off unless
 *  `adb shell setprop log.tag.IsoStats DEBUG` before the app starts): node
 *  compositions, and each patch's ops by how they applied. The drag
 *  benchmark reads them to check that a drag frame composes nothing. */
object IsoStats {
    @JvmField var enabled: Boolean = false
    @JvmField var compositions: Long = 0
    /** Attribute ops that changed only the drawn transform or opacity (the
     *  layer written in place), that changed nothing, and the rest. */
    @JvmField var layerOps: Long = 0
    @JvmField var unchangedOps: Long = 0
    @JvmField var otherOps: Long = 0
}
