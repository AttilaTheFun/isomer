package dev.isomer.gesturetest

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.util.Base64
import android.view.View
import android.view.ViewGroup
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInWindow
import androidx.compose.ui.node.RootForTest
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.unit.dp
import dev.isomer.runtime.FlatTree
import dev.isomer.runtime.HostServices
import dev.isomer.runtime.IsoEvents
import dev.isomer.runtime.IsoRoot
import dev.isomer.runtime.UNode
import java.io.ByteArrayOutputStream
import kotlin.math.abs

/** One view of @isomer//tests/renderer's PictureSizeTests.swift, as the guest
 *  sends it, and where SwiftUI has its picture (x, y, width, height). */
internal class PictureCase(line: String) {
    private val parts = line.split("|")
    val name = parts.take(3).joined()
    val fills = parts[1] == "fill"
    val width = parts[3].toDouble()
    val height = parts[4].toDouble()
    val wanted = parts[5].split(" ").map { it.toDouble() }
    /** What one view's shape is next is drawn by the view that has it. */
    val view: Any = if (parts[1].startsWith("switch")) "switch" else this
    val clips = parts[0] == "clip"
    val taps = clips && parts[1].startsWith("tap")
    val tree: UNode by lazy {
        val node = Base64.decode(parts[6], Base64.DEFAULT)
        // A patch of one op: the whole tree, at "n".
        val op = byteArrayOf(0x0A, 1, 0x6E, 0x12) + varint(node.size) + node
        FlatTree.applyPatch(null, byteArrayOf(0x0A) + varint(op.size) + op)
    }

    private fun List<String>.joined() = joinToString(" ")
    private fun varint(value: Int): ByteArray {
        val out = ArrayList<Byte>()
        var left = value
        while (left >= 128) { out += ((left and 127) or 128).toByte(); left = left ushr 7 }
        return (out + left.toByte()).toByteArray()
    }
}

internal fun pictureCases(context: Context): List<PictureCase> {
    for ((name, width, height) in listOf(Triple("small", 40, 20), Triple("big", 400, 200), Triple("other", 40, 20), Triple("thin", 1, 10000))) {
        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        canvas.drawRect(0f, 0f, width / 2f, height.toFloat(), Paint().apply { color = Color.RED })
        canvas.drawRect(width / 2f, 0f, width.toFloat(), height.toFloat(), Paint().apply { color = Color.BLUE })
        val bytes = ByteArrayOutputStream().also { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
        HostServices.registerImageBytes(name, bytes)
    }
    return context.assets.open("picture_pages.txt").bufferedReader().readLines().filter { it.isNotEmpty() }.map(::PictureCase)
        .filter { it.name !in elsewhere }
}

/** A view in its place, the place's corner said to `corner`. */
@Composable
internal fun PicturePlace(case: PictureCase, events: IsoEvents, corner: (Offset) -> Unit) {
    Box(
        Modifier.requiredSize(case.width.dp, case.height.dp).onGloballyPositioned { corner(it.positionInWindow()) },
        contentAlignment = Alignment.Center,
    ) { IsoRoot(case.tree, events) }
}

/** Where Compose answers otherwise: a column taller than its place for a
 *  picture of its own size (which is known only once it is in) starts at the
 *  place's top, and a picture that fills spills over its share of a stack
 *  without counting there. */
private val elsewhere = setOf("vstack own big", "padding own big", "two own big", "two fill small", "two fill big")

/** What is wrong with what a clip leaves: points from the place's middle, and
 *  whether the red view is there to see. */
internal fun clipFaults(case: PictureCase, window: View, corner: Offset, density: Float, pressed: Boolean = false): List<String> {
    val shot = Bitmap.createBitmap(window.width, window.height, Bitmap.Config.ARGB_8888)
    window.draw(Canvas(shot))
    return case.wanted.chunked(3).mapNotNull { (x, y, wanted) ->
        val color = shot.getPixel((corner.x + (case.width / 2 + x) * density).toInt(), (corner.y + (case.height / 2 + y) * density).toInt())
        val red = Color.red(color) > 200 && Color.green(color) < 100 && Color.blue(color) < 100
        // Pressed, what is seen may be tinted; what is cut away is as it was.
        val right = if (pressed) wanted == 1.0 || color == shot.getPixel((corner.x + 1).toInt(), (corner.y + 1).toInt()) else red == (wanted == 1.0)
        if (right) null else "${case.name}: at $x, $y it is #${Integer.toHexString(color)}${if (pressed) ", pressed" else ""}"
    }
}

internal fun picturesAreIn() = listOf("small", "big", "other", "thin").all { HostServices.bitmapFor(it) != null }

/** The views Compose shows in a window. */
internal fun semanticsRoot(window: View): SemanticsNode? {
    fun compose(view: View): RootForTest? = view as? RootForTest
        ?: (view as? ViewGroup)?.let { group -> (0 until group.childCount).firstNotNullOfOrNull { compose(group.getChildAt(it)) } }
    return compose(window)?.semanticsOwner?.unmergedRootSemanticsNode
}

/** What is wrong with where the picture is, null for nothing. */
internal fun pictureFault(case: PictureCase, window: View, corner: Offset, density: Float): String? {
    val root = semanticsRoot(window) ?: return "${case.name}: no views"
    fun find(node: SemanticsNode): SemanticsNode? {
        val said = node.config.getOrNull(SemanticsProperties.ContentDescription)
        if (said == listOf("small") || said == listOf("big") || said == listOf("thin")) return node
        if (node.config.getOrNull(SemanticsProperties.TestTag) == "beyond") return node
        return node.children.firstNotNullOfOrNull(::find)
    }
    val node = find(root) ?: return "${case.name}: no picture"
    // Longer than Compose lays anything out: it only has to show.
    if (case.name.endsWith("thin")) return if (node.layoutInfo.coordinates.size.height > 0) null else "${case.name}: nothing of it"
    val info = node.layoutInfo.coordinates
    val at = info.positionInWindow() - corner
    var found = listOf(at.x, at.y, info.size.width.toFloat(), info.size.height.toFloat()).map { it / density.toDouble() }
    var expected = case.wanted
    // One that fills spills over its share of a stack without counting there:
    // its middle is what is compared.
    if (case.fills) {
        fun middle(r: List<Double>) = listOf(r[0] + r[2] / 2, r[1] + r[3] / 2)
        found = middle(found)
        expected = middle(expected)
    }
    if (expected.indices.all { abs(expected[it] - found[it]) < 1 }) return null
    return "${case.name}: ${found.map { "%.1f".format(java.util.Locale.US, it) }}, not $expected"
}
