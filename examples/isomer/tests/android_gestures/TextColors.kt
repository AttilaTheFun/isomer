package dev.isomer.gesturetest

import dev.isomer.runtime.HostServices
import org.json.JSONArray
import org.json.JSONObject

/** What is wrong with the pictures the GPU renderer gets of a text whose
 *  characters have colours of their own: each keeps its place and has its
 *  colour, over an emoji, an empty line and a wrap. */
internal fun textColorFaults(): List<String> {
    class Picture(text: String, wrap: Double, runs: List<Pair<IntRange, List<Double>>>) {
        val bytes: ByteArray
        val width: Int
        val height: Int
        init {
            val spec = JSONObject().put("kind", "text").put("design", "monospaced").put("text", text)
                .put("size", 20).put("weight", 400).put("wrap", wrap).put("r", 0).put("g", 0).put("b", 0).put("a", 1)
            if (runs.isNotEmpty()) spec.put("colors", JSONArray(runs.map { (range, color) ->
                JSONArray(listOf<Any>(range.first, range.last - range.first + 1) + color)
            }))
            bytes = HostServices.rasterizeSpec(spec.toString())
            fun size(at: Int) = (0..3).sumOf { (bytes[at + it].toInt() and 0xFF) shl (8 * it) }
            width = size(0)
            height = size(4)
        }
        fun channel(x: Int, y: Int, channel: Int) = bytes[8 + (y * width + x) * 4 + channel].toInt() and 0xFF
    }

    val text = "let \u00E9\uD83D\uDE00\n\nreturn it // twice"
    val red = listOf(1.0, 0.0, 0.0, 1.0)
    val blue = listOf(0.0, 0.0, 1.0, 1.0)
    val runs = listOf(0..2 to red, text.indexOf("it")..text.indexOf("//") + 1 to blue)
    val cell = (Picture("M".repeat(20), 0.0, emptyList()).width - Picture("M".repeat(10), 0.0, emptyList()).width) / 10.0
    val wrap = cell * 10 / HostServices.density
    val plain = Picture(text, wrap, emptyList())
    val colored = Picture(text, wrap, runs)

    val wrong = ArrayList<String>()
    if (colored.width != plain.width || colored.height != plain.height) {
        return listOf("coloured text is ${colored.width}x${colored.height}, not ${plain.width}x${plain.height}")
    }
    // Its lines, and the colour channel of each character: 3 for black.
    val lines = listOf("let \u00E9" to "00033", "" to "", "return it" to "333333322", "// twice" to "22333333")
    val lineHeight = colored.height / lines.size.toDouble()
    lines.forEachIndexed { row, (line, channels) ->
        line.forEachIndexed { column, character ->
            if (character == ' ') return@forEachIndexed
            var ink = 0
            var off = 0
            var moved = 0
            var darkest = ""
            var most = 0
            for (y in (row * lineHeight).toInt() until ((row + 1) * lineHeight).toInt()) {
                // Not the cell's edges, where a neighbour's ink can be.
                for (x in (column * cell).toInt() + 2 until ((column + 1) * cell).toInt() - 1) {
                    val alpha = colored.channel(x, y, 3)
                    if (Math.abs(alpha - plain.channel(x, y, 3)) > 2) moved++
                    if (alpha < 32) continue
                    ink++
                    if (alpha > most) {
                        most = alpha
                        darkest = (0..3).joinToString(",") { colored.channel(x, y, it).toString() }
                    }
                    for (channel in 0..2) {
                        val wanted = if (channels[column] - '0' == channel) alpha else 0
                        if (Math.abs(colored.channel(x, y, channel) - wanted) > 3) { off++; break }
                    }
                }
            }
            if (ink == 0 || off > 0 || moved > 0) {
                wrong += "\"$character\" of \"$line\": $ink pixels, $off in another colour ($darkest), $moved moved"
            }
        }
    }
    return wrong
}
