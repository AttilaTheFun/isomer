package dev.isomer.gesturetest

import dev.isomer.runtime.HostServices
import org.json.JSONArray
import org.json.JSONObject

private val black = listOf(0.0, 0.0, 0.0)
private val red = listOf(1.0, 0.0, 0.0)
private val blue = listOf(0.0, 0.0, 1.0)

/** What is wrong with the pictures the GPU renderer gets of a text whose
 *  characters have colours of their own, over an emoji, an empty line and a
 *  wrap: each character looks as it does in the whole text in its colour. */
internal fun textColorFaults(): List<String> {
    class Picture(text: String, wrap: Double, color: List<Double>, runs: List<Pair<IntRange, List<Double>>> = emptyList()) {
        private val bytes: ByteArray
        val width: Int
        val height: Int
        init {
            val spec = JSONObject().put("kind", "text").put("design", "monospaced").put("text", text)
                .put("size", 20).put("weight", 400).put("wrap", wrap)
                .put("r", color[0]).put("g", color[1]).put("b", color[2]).put("a", 1)
            if (runs.isNotEmpty()) spec.put("colors", JSONArray(runs.map { (range, own) ->
                JSONArray(listOf<Any>(range.first, range.last - range.first + 1) + own + 1.0)
            }))
            bytes = HostServices.rasterizeSpec(spec.toString())
            fun size(at: Int) = (0..3).sumOf { (bytes[at + it].toInt() and 0xFF) shl (8 * it) }
            width = size(0)
            height = size(4)
        }
        fun pixel(x: Int, y: Int) = List(4) { bytes[8 + (y * width + x) * 4 + it].toInt() and 0xFF }
    }

    val text = "let \u00E9\uD83D\uDE00\n\nreturn it // twice\n    and more words"
    val runs = listOf(0..2 to red, text.indexOf("it")..text.indexOf("//") + 1 to blue,
        text.indexOf("more")..text.length - 1 to red)
    val cell = (Picture("M".repeat(20), 0.0, black).width - Picture("M".repeat(10), 0.0, black).width) / 10.0
    val wrap = cell * 10 / HostServices.density
    val colored = Picture(text, wrap, black, runs)
    val whole = mapOf('k' to Picture(text, wrap, black), 'r' to Picture(text, wrap, red), 'b' to Picture(text, wrap, blue))

    val wrong = ArrayList<String>()
    for (picture in whole.values) if (colored.width != picture.width || colored.height != picture.height) {
        return listOf("coloured text is ${colored.width}x${colored.height}, not ${picture.width}x${picture.height}")
    }
    // Its lines, and the colour of each character. A paragraph that is wrapped
    // loses the spaces it begins with.
    val lines = listOf("let \u00E9" to "rrrkk", "" to "", "return it" to "kkkkkkkbb", "// twice" to "bbkkkkkk",
        "and more" to "kkkkrrrr", "words" to "rrrrr")
    val lineHeight = colored.height / lines.size.toDouble()
    lines.forEachIndexed { row, (line, colors) ->
        line.forEachIndexed { column, character ->
            if (character == ' ') return@forEachIndexed
            // How many of its pixels differ from the whole text's in each colour.
            val differ = whole.mapValues { 0 }.toMutableMap()
            for (y in (row * lineHeight).toInt() until ((row + 1) * lineHeight).toInt()) {
                // Not the cell's edges, where a neighbour's ink can be.
                for (x in (column * cell).toInt() + 2 until ((column + 1) * cell).toInt() - 1) {
                    val pixel = colored.pixel(x, y)
                    for ((color, picture) in whole) {
                        val other = picture.pixel(x, y)
                        if ((0..3).any { Math.abs(pixel[it] - other[it]) > 2 }) differ[color] = differ[color]!! + 1
                    }
                }
            }
            if (differ.any { (color, pixels) -> (color == colors[column]) != (pixels == 0) }) {
                wrong += "\"$character\" of \"$line\" should be ${colors[column]}; pixels unlike each colour's: $differ"
            }
        }
    }
    return wrong
}
