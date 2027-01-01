package dev.isomer.gesturetest

import android.content.Context
import android.view.View
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.layout.AlignmentLine
import androidx.compose.ui.layout.FirstBaseline
import androidx.compose.ui.layout.LastBaseline
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.positionInWindow
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import kotlin.math.abs

/** One row of @isomer//tests/renderer's BaselineTests.swift, as the guest sends
 *  it, and what of each view stands on the row's line of text. */
internal class BaselineCase(line: String) {
    private val parts = line.split("|")
    val guide = parts[0]
    val row = parts[1]
    val name = "$guide $row"
    val stands = parts[2].split(" ")
    val place = PictureCase("baseline|plain|$name|360|180|0 0 0 0|${parts[3]}")
}

internal fun baselineCases(context: Context): List<BaselineCase> =
    context.assets.open("baseline_pages.txt").bufferedReader().readLines().filter { it.isNotEmpty() }.map(::BaselineCase)

/** What is wrong with the row, null for nothing. */
internal fun baselineFault(case: BaselineCase, window: View, density: Float): String? {
    val root = semanticsRoot(window) ?: return "${case.name}: no views"
    fun find(node: SemanticsNode, tag: String): SemanticsNode? =
        if (node.config.getOrNull(SemanticsProperties.TestTag) == tag) node else node.children.firstNotNullOfOrNull { find(it, tag) }
    fun place(at: LayoutCoordinates) = at.positionInWindow().let { Rect(it.x, it.y, it.x + at.size.width, it.y + at.size.height) }
    val row = find(root, "row")?.let { place(it.layoutInfo.coordinates) } ?: return "${case.name}: no row"
    val views = case.stands.indices.map { find(root, "$it")?.layoutInfo?.coordinates ?: return "${case.name}: no view $it" }
    val boxes = views.map(::place)
    fun near(a: Float, b: Float) = abs(a - b) < 1.5f * density.coerceAtLeast(1f)
    if (case.guide == "center") {
        return if (boxes.all { near(it.center.y, row.center.y) }) null else "${case.name}: not in the middle"
    }
    val guide = if (case.guide == "last") LastBaseline else FirstBaseline
    val lines = case.stands.indices.map { i ->
        when (val stands = case.stands[i]) {
            "box" -> boxes[i].bottom
            // (The words' own line, not the one the row was told.)
            "text", "title" -> wordsLine(find(root, "$i")!!, guide, last = case.guide == "last" && stands == "text") ?: return "${case.name}: no words in $i"
            else -> boxes[i].center.y + 0.3523f * stands.toFloat() * density
        }
    }
    val shown = { values: List<Float> -> values.joinToString { "%.1f".format(java.util.Locale.US, (it - row.top) / density) } }
    if (!lines.all { near(it, lines[0]) }) return "${case.name}: lines at ${shown(lines)}"
    val over = boxes.minOf { it.top } - row.top
    val under = row.bottom - boxes.maxOf { it.bottom }
    val fits = if (case.row == "tall") near(over, under) else near(over, 0f) && near(under, 0f)
    return if (fits) null else "${case.name}: ${over / density} over, ${under / density} under"
}

/** Where a view's first or last line of words stands in the window. */
private fun wordsLine(node: SemanticsNode, guide: AlignmentLine, last: Boolean): Float? {
    val words = ArrayList<SemanticsNode>()
    fun walk(at: SemanticsNode) {
        if (at.config.getOrNull(SemanticsProperties.Text) != null) words += at
        at.children.forEach(::walk)
    }
    walk(node)
    // (The line is the text modifier's, around the innermost coordinates.)
    val word = (if (last) words.lastOrNull() else words.firstOrNull())?.layoutInfo?.coordinates ?: return null
    val outside = word.parentLayoutCoordinates
    var at: LayoutCoordinates? = word
    while (at != null && at !== outside) {
        val line = at[guide]
        if (line != AlignmentLine.Unspecified) return at.positionInWindow().y + line
        at = at.parentCoordinates
    }
    return null
}
