package dev.isomer.runtime


// UNode and NodeAttrs (the retained node this decoder emits, and its typed
// attributes) live in UNode.kt.

/**
 * Decodes the render tree (shared/wire/tree.proto: protobuf) into a retained
 * [UNode] tree. Hand-written against protobuf's wire format; the field
 * numbers MUST match tree.proto's.
 */
object FlatTree {
    private val KINDS = arrayOf(
        "box", "text", "shape", "stack", "spacer", "divider", "scroll", "image",
        "textField", "slider", "gradient", "hostView", "progress", "presentation",
    )
    private val AXES = arrayOf("h", "v", "z")
    private val ALIGN_H = arrayOf("leading", "center", "trailing")
    private val ALIGN_V = arrayOf("top", "center", "bottom")
    private val SHAPES = arrayOf("rect", "circle", "capsule")
    private val STYLES = arrayOf("sheet", "popover", "alert")

    /** Protobuf's fields in `bytes[from, to)`, one at a time. */
    internal class Reader(val bytes: ByteArray, from: Int, private val to: Int) {
        var pos = from
        fun done() = pos >= to

        /** A varint's low 64 bits. */
        fun varint(): Long {
            var result = 0L
            var shift = 0
            while (true) {
                val byte = bytes[pos++].toInt()
                if (shift < 64) result = result or ((byte and 0x7f).toLong() shl shift)
                if (byte and 0x80 == 0) return result
                shift += 7
            }
        }

        /** The next field's number and wire type. */
        fun tag(): Pair<Int, Int> {
            val tag = varint().toInt()
            return Pair(tag ushr 3, tag and 7)
        }

        fun int32() = varint().toInt()
        fun bool() = varint() != 0L
        fun double(): Double {
            var bits = 0L
            for (i in 0 until 8) bits = bits or ((bytes[pos + i].toLong() and 0xff) shl (8 * i))
            pos += 8
            return java.lang.Double.longBitsToDouble(bits)
        }
        fun float(): Float {
            var bits = 0
            for (i in 0 until 4) bits = bits or ((bytes[pos + i].toInt() and 0xff) shl (8 * i))
            pos += 4
            return java.lang.Float.intBitsToFloat(bits)
        }

        /** A length-delimited field's bounds; the reader moves past it. */
        fun span(): IntRange {
            val length = varint().toInt()
            val from = pos
            pos += length
            return from until pos
        }

        fun string(): String {
            val span = span()
            return String(bytes, span.first, span.last - span.first + 1, Charsets.UTF_8)
        }

        fun skip(type: Int) {
            when (type) {
                0 -> varint()
                1 -> pos += 8
                2 -> pos += varint().toInt()
                5 -> pos += 4
            }
        }

        fun sub(span: IntRange) = Reader(bytes, span.first, span.last + 1)
    }

    private fun color(r: Reader): FloatArray {
        val out = FloatArray(4)
        while (!r.done()) {
            val (field, type) = r.tag()
            if (type == 5 && field in 1..4) out[field - 1] = r.float() else r.skip(type)
        }
        return out
    }

    private fun shadow(r: Reader, n: NodeAttrs) {
        var color = FloatArray(4)
        var radius = 0.0
        var x = 0.0
        var y = 0.0
        while (!r.done()) {
            val (field, type) = r.tag()
            when {
                field == 1 && type == 2 -> color = color(r.sub(r.span()))
                field == 2 && type == 5 -> radius = r.float().toDouble()
                field == 3 && type == 5 -> x = r.float().toDouble()
                field == 4 && type == 5 -> y = r.float().toDouble()
                else -> r.skip(type)
            }
        }
        n.shadowColor = color
        n.shadowRadius = radius
        n.shadowX = x
        n.shadowY = y
    }

    /**
     * Decodes one `Node` message into a [UNode]: its attributes into typed
     * fields ([NodeAttrs]), its children (field 45) into retained [UNode]s.
     */
    private fun node(r: Reader): UNode {
        val n = NodeAttrs()
        var hasAxis = false
        var options: ArrayList<String>? = null
        var params: Params.Builder? = null
        var padding: ArrayList<Double>? = null
        var children: ArrayList<UNode>? = null
        while (!r.done()) {
            val (field, type) = r.tag()
            when (field) {
                1 -> n.kind = KINDS.getOrElse(r.int32()) { "box" }
                2 -> n.v = r.string()
                3 -> n.num = r.double()
                4 -> n.id = r.string()
                5 -> n.size = r.double()
                6 -> n.weight = r.int32()
                7 -> n.color = color(r.sub(r.span()))
                8 -> n.lines = r.int32()
                9 -> n.shape = SHAPES[r.int32()]
                10 -> n.fill = color(r.sub(r.span()))
                11 -> n.stroke = color(r.sub(r.span()))
                12 -> n.strokeWidth = r.double()
                13 -> { n.axis = AXES[r.int32()]; hasAxis = true }
                14 -> n.spacing = r.double()
                15 -> n.min = r.double()
                16 -> n.src = r.string()
                17 -> n.remote = r.bool()
                18 -> n.resizable = r.bool()
                19 -> n.fit = r.bool()
                20 -> n.placeholder = r.string()
                21 -> n.edit = r.string()
                22 -> n.view = r.string()
                23 -> (options ?: ArrayList<String>().also { options = it }).add(r.string())
                24 -> {
                    val kv = r.sub(r.span())
                    var key = ""
                    var value = ""
                    while (!kv.done()) {
                        val (f, t) = kv.tag()
                        when {
                            f == 1 && t == 2 -> key = kv.string()
                            f == 2 && t == 2 -> value = kv.string()
                            else -> kv.skip(t)
                        }
                    }
                    // `.rotationEffect` travels as a param; it is a drawn
                    // transform here, beside the offset and scale.
                    if (key == "rotation") n.wireRotation = value.toDoubleOrNull()
                    else (params ?: Params.Builder().also { params = it }).put(key, value)
                }
                25 -> n.growW = r.bool()
                26 -> n.growH = r.bool()
                27 -> n.alignH = ALIGN_H[r.int32()]
                28 -> n.alignV = ALIGN_V[r.int32()]
                29 -> shadow(r.sub(r.span()), n)
                30 -> {
                    val list = padding ?: ArrayList<Double>(4).also { padding = it }
                    if (type == 2) {
                        val packed = r.sub(r.span())
                        while (!packed.done()) list.add(packed.double())
                    } else {
                        list.add(r.double())
                    }
                }
                31 -> n.width = r.double()
                32 -> n.height = r.double()
                33 -> n.expandW = r.bool()
                34 -> n.expandH = r.bool()
                35 -> n.radius = r.double()
                36 -> n.wireOpacity = r.double()
                37 -> n.bg = color(r.sub(r.span()))
                38 -> n.gradient = r.string()
                39 -> n.tap = r.string()
                40 -> n.feedback = r.int32()
                41 -> n.style = STYLES[r.int32()]
                42 -> n.title = r.string()
                43 -> n.message = r.string()
                44 -> n.dismiss = r.string()
                45 -> (children ?: ArrayList<UNode>().also { children = it }).add(node(r.sub(r.span())))
                46 -> n.wireOffsetX = r.double()
                47 -> n.wireOffsetY = r.double()
                48 -> n.wireScale = r.double()
                49 -> n.drag = r.string()
                // Identity among its siblings: what composables key on.
                50 -> n.key = r.string()
                else -> r.skip(type)
            }
        }
        if (!hasAxis && (n.kind == "stack" || n.kind == "scroll")) n.axis = "h"
        n.options = options
        params?.let { n.params = it.build() }
        padding?.let { n.padding = it.toDoubleArray() }
        return UNode(n, children ?: emptyList())
    }

    /**
     * Apply a `Patch` (shared/wire/tree.proto, emitted by
     * FlatTreeEncoder.encodePatch) to the retained tree, returning the new root.
     *
     * A persistent tree: only the nodes on each op's path are rebuilt, and
     * every off-path node keeps its [UNode] instance, so the skippable
     * [IsoNode] composes only the path to each change and the changed
     * subtree. An attributes op that changes nothing keeps the node (and so
     * its path) as it was; one that changes only the drawn transform or
     * opacity writes the node's [NodeLayer] and keeps it too, so the frame
     * draws again without composing anything. The first patch after the
     * reactor enables diffs is a single root op = the whole tree.
     */
    fun applyPatch(retained: UNode?, bytes: ByteArray): UNode {
        val r = Reader(bytes, 0, bytes.size)
        var root = retained
        while (!r.done()) {
            val (field, type) = r.tag()
            if (field != 1 || type != 2) { r.skip(type); continue } // Patch.ops
            val op = r.sub(r.span())
            var path: String? = null
            var decoded: UNode? = null
            var attrsOnly = false
            var reorder = false
            val order = ArrayList<Int>()
            val inserts = ArrayList<UNode>()
            while (!op.done()) {
                val (f, t) = op.tag()
                when {
                    f == 1 && t == 2 -> path = op.string()
                    f == 2 && t == 2 -> decoded = node(op.sub(op.span()))
                    f == 3 && t == 0 -> attrsOnly = op.bool()
                    f == 4 && t == 2 -> {
                        val packed = op.sub(op.span())
                        while (!packed.done()) order.add(packed.int32())
                    }
                    f == 4 && t == 0 -> order.add(op.int32())
                    f == 5 && t == 2 -> inserts.add(node(op.sub(op.span())))
                    f == 6 && t == 0 -> reorder = op.bool()
                    else -> op.skip(t)
                }
            }
            val opPath = path ?: continue
            if (reorder || order.isNotEmpty()) {
                root = root?.let { reorderAt(it, segments(opPath), order.toIntArray(), inserts) }
                continue
            }
            val node = decoded ?: continue
            root = applyOp(root, segments(opPath), node, attrsOnly)
        }
        // Non-null after the first (root) op; the empty box guards a degenerate
        // empty-ops patch against a still-empty retained tree.
        return root ?: UNode(NodeAttrs(), emptyList())
    }

    /** A positional path's child indices ("n.0.12" -> [0, 12]; "n" -> []). */
    private fun segments(path: String): IntArray {
        var count = 0
        for (c in path) if (c == '.') count++
        val out = IntArray(count)
        var at = 0
        var value = 0
        var started = false
        for (c in path) {
            if (c == '.') {
                if (started) out[at++] = value
                value = 0
                started = true
            } else if (started) {
                value = value * 10 + (c - '0')
            }
        }
        if (started && at < count) out[at] = value
        return out
    }

    /** Splices [decoded] into [root] at [segments]. attrs-only keeps the
     *  retained node's children; otherwise the decoded subtree (with its own
     *  children) replaces it. */
    private fun applyOp(root: UNode?, segments: IntArray, decoded: UNode, attrsOnly: Boolean): UNode {
        if (segments.isEmpty()) {
            return if (attrsOnly) withAttrs(root, decoded.attrs) else decoded
        }
        return replaceAt(root!!, segments, 0, decoded, attrsOnly)
    }

    /** [old] with the attributes an attrs-only op sent: [old] itself when
     *  nothing changed, or when only the drawn transform or opacity did (its
     *  layer written, the modifiers' shape the same); a new node otherwise. */
    private fun withAttrs(old: UNode?, attrs: NodeAttrs): UNode {
        if (old == null) return UNode(attrs, emptyList())
        // (A view floated in a popup draws an offset-less copy of itself,
        // which a layer written in place would leave behind.)
        val same = old.attrs.sameExceptLayer(attrs) && old.attrs.layerMask == attrs.layerMask &&
            (old.attrs.sameLayer(attrs) || old.attrs.params.str("float") != "1")
        if (same) {
            if (old.layer != null && !old.layer.matches(attrs)) {
                old.layer.set(attrs)
                if (IsoStats.enabled) IsoStats.layerOps++
            } else if (IsoStats.enabled) {
                IsoStats.unchangedOps++
            }
            return old
        }
        if (IsoStats.enabled) IsoStats.otherOps++
        return UNode(attrs, old.children)
    }

    /** The node at [segments] gets, for each [order] entry, its retained
     *  child at that index (same [UNode], so Compose skips it) or for -1 the
     *  next of [inserts]. Copy-on-write along the path. */
    private fun reorderAt(root: UNode, segments: IntArray, order: IntArray, inserts: List<UNode>): UNode {
        if (IsoStats.enabled) IsoStats.otherOps++
        fun rebuild(cur: UNode, depth: Int): UNode {
            if (depth == segments.size) {
                var next = 0
                val kids = order.map { index ->
                    if (index >= 0 && index < cur.children.size) cur.children[index] else inserts[next++]
                }
                return cur.withChildren(kids)
            }
            val index = segments[depth]
            val child = cur.children[index]
            val rebuilt = rebuild(child, depth + 1)
            if (rebuilt === child) return cur
            val kids = ArrayList(cur.children)
            kids[index] = rebuilt
            return cur.withChildren(kids)
        }
        return rebuild(root, 0)
    }

    private fun replaceAt(
        cur: UNode, segments: IntArray, depth: Int, decoded: UNode, attrsOnly: Boolean,
    ): UNode {
        val index = segments[depth]
        val child = cur.children[index]
        val newChild = if (depth == segments.lastIndex) {
            if (attrsOnly) withAttrs(child, decoded.attrs) else {
                if (IsoStats.enabled) IsoStats.otherOps++
                decoded
            }
        } else {
            replaceAt(child, segments, depth + 1, decoded, attrsOnly)
        }
        // Unchanged below: so is this node, and the path above it.
        if (newChild === child) return cur
        val newChildren = ArrayList(cur.children)
        newChildren[index] = newChild
        return cur.withChildren(newChildren)
    }
}

/**
 * A lazy List's rows as its host draws them: the column's children, each
 * span of rows off screen (a cell with params "spanKeys", "spanPrefix",
 * "spanSuffix": FlatTreeEncoder.rowSpanParams) in place of the placeholder
 * rows it stands for, one per key. The retained tree keeps a span as one
 * node, as the wire has it (a patch's paths count it once); only the list
 * sees its rows, and makes a row's placeholder when it asks for that row.
 */
internal class ListRows private constructor(
    private val children: List<UNode>,
    /** Where each child's rows start among the rows, and the row count last. */
    private val starts: IntArray,
) : AbstractList<UNode>() {
    /** The placeholders made so far, by row. */
    private val made = arrayOfNulls<UNode>(starts[children.size])
    /** Each span's keys, split when first asked for. */
    private val keys = arrayOfNulls<List<String>>(children.size)

    override val size: Int get() = starts[children.size]

    override fun get(index: Int): UNode {
        if (index < 0 || index >= size) throw IndexOutOfBoundsException("row $index of $size")
        made[index]?.let { return it }
        // The child holding the row: the last whose rows start at or before it.
        var lo = 0
        var hi = children.size - 1
        while (lo < hi) {
            val mid = (lo + hi + 1) ushr 1
            if (starts[mid] <= index) lo = mid else hi = mid - 1
        }
        val child = children[lo]
        if (!isSpan(child)) return child
        val spanKeys = keys[lo] ?: spanKeys(child).also { keys[lo] = it }
        val spanParams = child.attrs.params
        val rowKey = spanParams.str("spanPrefix") + spanKeys[index - starts[lo]] + spanParams.str("spanSuffix")
        val rowParams = spanParams.with(remove = SPAN_PARAMS)
        val row = UNode(child.attrs.copy { key = rowKey; params = rowParams }, emptyList())
        made[index] = row
        return row
    }

    companion object {
        private val SPAN_PARAMS = listOf("spanKeys", "spanPrefix", "spanSuffix")
        private const val SEPARATOR = '\u001E'

        fun isSpan(c: UNode): Boolean = c.attrs.params.has("spanKeys")

        private fun spanKeys(c: UNode): List<String> = c.attrs.params.str("spanKeys").split(SEPARATOR)

        /** How many rows a span stands for (its keys, counted unsplit). */
        private fun spanCount(c: UNode): Int {
            val joined = c.attrs.params.str("spanKeys")
            var count = 1
            for (ch in joined) if (ch == SEPARATOR) count++
            return count
        }

        /** The rows of a list's column: its children themselves when it has
         *  no span. */
        fun of(children: List<UNode>): List<UNode> {
            if (children.none(::isSpan)) return children
            val starts = IntArray(children.size + 1)
            for (i in children.indices) starts[i + 1] = starts[i] + if (isSpan(children[i])) spanCount(children[i]) else 1
            return ListRows(children, starts)
        }
    }
}
