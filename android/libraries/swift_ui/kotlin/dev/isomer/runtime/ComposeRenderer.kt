package dev.isomer.runtime

// The Kotlin half of the JetpackComposeRenderer (the component-system
// renderer bound by nativeStart when the host asks for "jetpackCompose").
//
// Interprets the runtime's serialized view tree (docs/renderer_layers.md) as
// Material 3 composables: stacks become Column/Row/Box, chrome host views
// become TopAppBar/NavigationBar/DropdownMenu/Switch/DatePickerDialog, and
// presentations become ModalBottomSheet/AlertDialog — the app should feel
// like a Material app, not a redrawn iOS one. Interactive nodes report back
// through SwiftUIBridge.nativeHostEvent (which feeds Runtime.hostViewEvent).
// Compose owns layout and recomposition — the runtime never computes frames
// or emits a draw list under this binding.

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.border
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.material3.RadioButton
import androidx.compose.ui.semantics.Role
import kotlinx.coroutines.launch
import androidx.compose.foundation.interaction.DragInteraction
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.graphics.Brush
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.ColorScheme
import androidx.compose.ui.draw.blur
import androidx.compose.ui.zIndex
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.FloatingActionButton
import androidx.compose.material3.ExtendedFloatingActionButton
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.absolutePadding
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.LocalConfiguration
import android.app.Activity
import android.webkit.WebView
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.indication
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.ui.input.pointer.AwaitPointerEventScope
import androidx.compose.ui.input.pointer.PointerInputChange
import androidx.compose.ui.input.pointer.PointerEvent
import androidx.compose.ui.input.pointer.positionChangedIgnoreConsumed
import androidx.compose.ui.input.pointer.changedToUpIgnoreConsumed
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.input.pointer.PointerInputScope
import androidx.compose.ui.input.pointer.SuspendingPointerInputModifierNode
import androidx.compose.ui.node.DelegatingNode
import androidx.compose.ui.node.ModifierNodeElement
import androidx.compose.ui.node.PointerInputModifierNode
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.center
import androidx.compose.animation.core.VectorConverter
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.composed
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.runtime.withFrameNanos
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.selection.DisableSelection
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isAltPressed
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.isMetaPressed
import androidx.compose.ui.input.key.isShiftPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.input.key.utf16CodePoint
import androidx.compose.foundation.verticalScroll
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.ArrowDropDown
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Badge
import androidx.compose.material3.BadgedBox
import androidx.compose.material3.CenterAlignedTopAppBar
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DatePicker
import androidx.compose.material3.DatePickerDefaults
import androidx.compose.material3.DatePickerDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SelectableDates
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.VerticalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ProgressIndicatorDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.SheetValue
import androidx.compose.material3.BottomSheetDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.withStyle
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.unit.IntOffset
import androidx.compose.foundation.layout.offset
import kotlin.math.roundToInt
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.lightColorScheme
import androidx.compose.material3.rememberDatePickerState
import androidx.compose.material3.TimePicker
import androidx.compose.material3.rememberTimePickerState
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.movableContentOf
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.LocalSaveableStateRegistry
import androidx.compose.runtime.saveable.SaveableStateRegistry
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.semantics.toggleableState
import androidx.compose.ui.state.ToggleableState
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.dismiss
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.semantics.testTagsAsResourceId
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.animation.core.tween
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.Animatable
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.isSpecified
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.layout.IntrinsicMeasurable
import androidx.compose.ui.layout.IntrinsicMeasureScope
import androidx.compose.ui.layout.Measurable
import androidx.compose.ui.layout.MeasurePolicy
import androidx.compose.ui.layout.MeasureResult
import androidx.compose.ui.layout.MeasureScope
import androidx.compose.ui.semantics.text
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.layout.AlignmentLine
import androidx.compose.ui.layout.FirstBaseline
import androidx.compose.ui.layout.LastBaseline
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.LayoutModifier
import androidx.compose.ui.layout.layout
import androidx.compose.ui.window.PopupProperties
import androidx.compose.ui.window.Popup
import androidx.compose.ui.layout.positionInWindow
import androidx.compose.ui.layout.Placeable
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.offset
import androidx.compose.ui.unit.constrainWidth
import androidx.compose.ui.unit.constrainHeight
import androidx.compose.ui.layout.SubcomposeLayout
import androidx.compose.material3.LocalContentColor
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.layout.wrapContentWidth
import androidx.compose.foundation.Canvas
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawOutline
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.sp
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.viewinterop.AndroidView
import org.json.JSONArray
import org.json.JSONObject

/** The latest retained render tree from Swift; recomposition follows the state.
 *  Unchanged subtrees keep their [UNode] identity across updates (see
 *  [FlatTree.applyPatch]) so the skippable
 *  [IsoNode] only recomposes the views that actually changed. */
open class IsoTreeState(val events: IsoEvents = IsoEvents()) {
    val tree = androidx.compose.runtime.mutableStateOf<UNode?>(null)
    private var statsChecked = false
    private var composedAt = 0L

    /** Apply a `Patch` buffer to the retained tree — the only wire format,
     *  compiled and wasm alike (the first patch is a full root op). Only the
     *  changed nodes' identities change. */
    fun applyPatch(bytes: ByteArray) {
        statsChecked = statsChecked || run {
            IsoStats.enabled = android.util.Log.isLoggable("IsoStats", android.util.Log.DEBUG)
            true
        }
        val before = if (IsoStats.enabled) longArrayOf(IsoStats.layerOps, IsoStats.unchangedOps, IsoStats.otherOps) else null
        android.os.Trace.beginSection("iso:patch")
        try { tree.value = FlatTree.applyPatch(tree.value, bytes) } finally { android.os.Trace.endSection() }
        // `adb shell setprop log.tag.IsoStats DEBUG` (before the app starts):
        // what each patch did, and how many nodes the one before it composed.
        if (before != null) {
            android.util.Log.d(
                "IsoStats",
                "[iso-stats] ops layer=${IsoStats.layerOps - before[0]} unchanged=${IsoStats.unchangedOps - before[1]} " +
                    "other=${IsoStats.otherOps - before[2]} | composed since the last patch=${IsoStats.compositions - composedAt}",
            )
            composedAt = IsoStats.compositions
        }
        // `adb shell setprop log.tag.IsoTree DEBUG`: the retained tree, one
        // line per node, for verifying a layout on a device.
        if (android.util.Log.isLoggable("IsoTree", android.util.Log.DEBUG)) {
            fun dump(n: UNode, depth: Int) {
                val j = n.attrs.toJson()
                val keys = j.keys().asSequence().filter { it != "ch" && it != "params" }.joinToString(" ") { k -> "$k=${j.opt(k).toString().take(if (k == "key") 400 else 40)}" }
                val params = j.optJSONObject("params")?.let { pj -> pj.keys().asSequence().joinToString(" ") { k -> "$k=${pj.opt(k).toString().take(30)}" } } ?: ""
                android.util.Log.d("IsoTree", "  ".repeat(depth) + keys + (if (params.isEmpty()) "" else " {$params}"))
                for (c in n.children) dump(c, depth + 1)
            }
            tree.value?.let { dump(it, 0) }
        }
        // Benchmark: the TapProbe's update signal, compiled and wasm alike
        // (a bare flag set; dormant without an armed probe).
        TapProbe.markUpdated()
        logTapLatency()
    }

    /** Benchmark hook: when a tree update is the response to a tap (sendEvent
     *  stamped IsoEventRouter.lastEventAt), log tap->tree latency. Uniform for the
     *  compiled cell (full trees) and the wasm cell (diff Patches) since both
     *  route tap -> sendEvent -> sink -> (in-process Swift | WasmKit reactor) ->
     *  applyPatch. See benchmarks/README.md. */
    private fun logTapLatency() {
        val at = IsoEventRouter.lastEventAt
        if (at > 0L) {
            IsoEventRouter.lastEventAt = 0L
            android.util.Log.i(
                "Isomer",
                "[iso-tap] latency=${android.os.SystemClock.uptimeMillis() - at}ms",
            )
        }
    }

    /** Drop the retained tree (e.g. a wasm bundle relaunch) so the next patch's
     *  root op rebuilds from scratch. */
    fun clear() {
        tree.value = null
    }
}

/** The app's own tree, which the compiled runtime, `IsomerRemote` and a
 *  whole-app WasmView draw into; its events go to [IsoEventRouter]. A view
 *  that draws a tree of its own beside it (a WasmView inside a compiled
 *  app) makes an [IsoTreeState] of its own and draws it with
 *  `IsoRoot(root, state.events)`. */
object ComposeTreeState : IsoTreeState(IsoEventRouter) {
    /** Bumped when an image loads, for every tree: the image cache is the
     *  process's. */
    val imageTick = mutableStateOf(0)
}

/** Where a tree's node events go. Defaults to a no-op so the interpreter carries NO
 *  dependency on the native `SwiftUIBridge` (that is what lets it run in the
 *  Swift-free wasm cell). The native compiled-Swift path installs a sink that
 *  feeds the in-process Swift runtime and pumps frames (see
 *  `installNativeEventSink`); the wasm WasmView (//android/libraries/wasm_view)
 *  installs a sink that routes to its WasmKit reactor. */
open class IsoEvents {
    var sink: (String, String) -> Unit = { _, _ -> }

    /** A field's key for `.onKeyPress`, answered synchronously: true when
     *  the app took it (and the field must not type it). */
    var keySink: (String, String) -> Boolean = { _, _ -> false }

    fun send(id: String, value: String) {
        if (id.isEmpty()) return
        IsoEventRouter.lastEventAt = android.os.SystemClock.uptimeMillis()
        sink(id, value)
    }
}

/** The app's own tree's events ([ComposeTreeState]'s), and the default
 *  [LocalIsoEvents]. */
object IsoEventRouter : IsoEvents() {
    /** Uptime (ms) the last real tap was dispatched, consumed by
     *  [ComposeTreeState.applyPatch] to log tap->tree latency. 0 = none pending. */
    @Volatile var lastEventAt: Long = 0L
}

/** The events of the tree being drawn: what the renderer's handlers send
 *  to. `IsoRoot` provides it, so a tree drawn inside another's host view
 *  (a WasmView in a compiled app) sends its own taps to its own sink. */
val LocalIsoEvents = androidx.compose.runtime.staticCompositionLocalOf<IsoEvents> { IsoEventRouter }

/** The Compose keys a `KeyEquivalent` names by AppKit's private-use characters. */
private val keyEquivalents = mapOf(
    Key.Enter to "\r", Key.NumPadEnter to "\r", Key.Backspace to "\u007f", Key.Delete to "\uf728",
    Key.Escape to "\u001b", Key.Tab to "\t",
    Key.DirectionUp to "\uf700", Key.DirectionDown to "\uf701",
    Key.DirectionLeft to "\uf702", Key.DirectionRight to "\uf703",
    Key.MoveHome to "\uf729", Key.MoveEnd to "\uf72b", Key.PageUp to "\uf72c", Key.PageDown to "\uf72d",
)

/** A hardware key event as `KeyPress(hostValue:)` reads it (see the web
 *  renderer's keyPress): true when the app took it. */
private fun keyPress(events: IsoEvents, id: String, event: androidx.compose.ui.input.key.KeyEvent, keyUp: Boolean): Boolean {
    val native = event.nativeKeyEvent
    val phase = when {
        event.type == KeyEventType.KeyUp -> if (keyUp) "u" else return false
        event.type != KeyEventType.KeyDown -> return false
        native.repeatCount > 0 -> "r"
        else -> "d"
    }
    val named = keyEquivalents[event.key]
    // The character the key types without Control/Alt (Ctrl+C is "c").
    val plain = native.getUnicodeChar(native.metaState and
        (android.view.KeyEvent.META_SHIFT_MASK or android.view.KeyEvent.META_CAPS_LOCK_ON))
    val key = named ?: if (plain > 0) String(Character.toChars(plain)) else return false
    var mods = phase
    if (event.isShiftPressed) mods += "s"
    if (event.isCtrlPressed) mods += "c"
    if (event.isAltPressed) mods += "o"
    if (event.isMetaPressed) mods += "m"
    if (native.isCapsLockOn) mods += "l"
    val chars = named ?: if (event.isCtrlPressed && key.length == 1 && key[0].code in 0x40..0x7f)
        (key.uppercase()[0].code and 0x1f).toChar().toString()
    else if (event.utf16CodePoint > 0) String(Character.toChars(event.utf16CodePoint)) else key
    return events.keySink(id, "$mods\u001f$key\u001f$chars")
}

/** The serialized gradient paint as a Brush: a gradient's shader is made for
 *  the box it fills (HostServices.kt's gradientShader, the canvas's too). */
private class GradientBrush(private val n: NodeAttrs, private val density: Float) : androidx.compose.ui.graphics.ShaderBrush() {
    override fun createShader(size: androidx.compose.ui.geometry.Size): android.graphics.Shader =
        n.gradientSpec?.let { gradientShader(it, size.width, size.height, density, perceptual = true) }
            ?: android.graphics.LinearGradient(0f, 0f, 1f, 1f, 0, 0, android.graphics.Shader.TileMode.CLAMP)

    // The same paint drawn again keeps its shader.
    override fun equals(other: Any?) = other is GradientBrush && other.n.gradient == n.gradient && other.density == density
    override fun hashCode() = n.gradient.hashCode()
}

/** The gradient paint of a node, `density` pixels to a point. */
private fun gradientBrush(n: NodeAttrs, density: Float): androidx.compose.ui.graphics.Brush? {
    val spec = n.gradientSpec ?: return null
    val stops = spec.optJSONArray("stops") ?: return null
    val colors = (0 until stops.length()).mapNotNull { index ->
        stops.getJSONObject(index).optJSONArray("c")?.let { a ->
            Color(a.optDouble(0, 0.0).toFloat(), a.optDouble(1, 0.0).toFloat(), a.optDouble(2, 0.0).toFloat(), a.optDouble(3, 1.0).toFloat())
        }
    }
    if (colors.isEmpty()) return null
    val isFlat = spec.optString("kind") == "solid" || colors.size == 1
    return if (isFlat) androidx.compose.ui.graphics.SolidColor(colors.first()) else GradientBrush(n, density)
}

/** A "#rrggbbaa" color, as tints and symbol styles travel. */
private fun hexColorOf(hex: String): Color? {
    val digits = hex.removePrefix("#")
    if (digits.length != 8) return null
    val value = digits.toLongOrNull(16) ?: return null
    return Color(
        red = ((value shr 24) and 0xff) / 255f, green = ((value shr 16) and 0xff) / 255f,
        blue = ((value shr 8) and 0xff) / 255f, alpha = (value and 0xff) / 255f)
}

/** One of a node's colours ("color", "fill", "stroke", "bg"). */
private fun colorOf(n: NodeAttrs, key: String): Color? {
    val a = when (key) {
        "color" -> n.color
        "fill" -> n.fill
        "stroke" -> n.stroke
        "bg" -> n.bg
        else -> null
    } ?: return null
    // A ground Swift names (a grouped list's, a cell's, a sheet's): the
    // Material role it is here.
    MaterialGrounds.named(n.params.str(if (key == "bg") "bgName" else key + "Name"))?.let { return it }
    return Color(a[0], a[1], a[2], a[3])
}

private fun Double?.orElse(fallback: Double): Double = this ?: fallback
private fun Int?.orElse(fallback: Int): Int = this ?: fallback

/** Swift's named grounds in the Material roles they are on Android: a
 *  grouped list's ground is the container tone, a cell on it the lowest (the
 *  highest in the dark), a sheet's ground the low container. Set by the theme
 *  as it composes; null (the colours as Swift resolved them) elsewhere. */
object MaterialGrounds {
    @Volatile var scheme: ColorScheme? = null
    @Volatile var dark: Boolean = false

    /** The role for a ground's name ("groupedBackground", "@0.50" for an
     *  opacity), or null for a name that is not a ground. */
    fun named(spec: String?): Color? {
        if (spec.isNullOrEmpty()) return null
        val s = scheme ?: return null
        val parts = spec.split("@")
        val base = when (parts[0]) {
            "groupedBackground", "barBackground", "groupBoxBackground" -> s.surfaceContainer
            "secondaryBackground", "groupBoxInner" -> if (dark) s.surfaceContainerHigh else s.surfaceContainerLowest
            "groupBoxInnermost" -> if (dark) s.surfaceContainerHighest else s.surfaceContainer
            "elevatedGroupedBackground" -> s.surfaceContainerLow
            "elevatedSecondaryBackground" -> if (dark) s.surfaceContainerHighest else s.surfaceContainerLowest
            else -> return null
        }
        val opacity = parts.getOrNull(1)?.toFloatOrNull() ?: 1f
        return base.copy(alpha = base.alpha * opacity)
    }
}

/** Shared decorations: size, shadow, corner clip, background, tap, padding. */
@OptIn(androidx.compose.ui.ExperimentalComposeUiApi::class)
private fun baseModifier(node: UNode, extra: Modifier, events: IsoEvents, density: Float, overflow: Alignment = Alignment.Center): Modifier {
    val n = node.attrs
    var m = extra
    // `.matchedGeometryEffect`: the node follows its key (matchedGeometry).
    n.params.let { p ->
        p.str("match").takeIf { it.isNotEmpty() }?.let { key -> m = m.matchedGeometry(key, p.str("matchProps")) }
    }
    // `.fixedSize`: the content at its ideal size on the fixed axes, however
    // little the parent offers.
    n.params.str("fixed").let { fixed ->
        // Overflowing its parent's room, it is placed by the parent's alignment.
        val bias = overflow as? androidx.compose.ui.BiasAlignment
        if (fixed.contains("h")) m = m.wrapContentWidth(
            align = bias?.let { androidx.compose.ui.BiasAlignment.Horizontal(it.horizontalBias) } ?: Alignment.CenterHorizontally,
            unbounded = true)
        if (fixed.contains("v")) m = m.wrapContentHeight(
            align = bias?.let { androidx.compose.ui.BiasAlignment.Vertical(it.verticalBias) } ?: Alignment.CenterVertically,
            unbounded = true)
    }
    node.rigid?.let { m = m.then(RigidFrame(it.width.dp, it.height.dp, overflow)) }
    // `.offset` / `.scaleEffect` / `.rotationEffect`: drawn moved, scaled or
    // turned, as SwiftUI's are, without changing the layout around them.
    // The values are read here, in the layer's block (the draw phase), from
    // the node's layer: a frame that changes only them (a drag, an
    // animation's) draws again without composing or laying anything out.
    // `.opacity` the same way, over the whole node (its own background
    // too), each drawing faded on its own (ModulateAlpha: no offscreen
    // layer), as SwiftUI fades overlapping content.
    val dragID = n.drag
    val magnifyID = n.params.str("magnify") ?: ""
    val layer = node.layer
    if (layer != null) {
        val transform = n.hasTransform()
        val opacity = n.hasOpacity()
        m = m.graphicsLayer {
            if (transform) {
                translationX = layer.offsetX * density
                translationY = layer.offsetY * density
                scaleX = layer.scale
                scaleY = layer.scale
                rotationZ = layer.rotation * RADIANS_TO_DEGREES
            }
            if (opacity) {
                alpha = layer.opacity
                compositingStrategy = androidx.compose.ui.graphics.CompositingStrategy.ModulateAlpha
            }
        }
        // A hit target where it is drawn: Compose hands a pointer outside an
        // ancestor's bounds to that ancestor's gestures only when it lands on
        // a pointer node below it, and SwiftUI's gestures around an offset or
        // zoomed view take touches wherever the view is drawn.
        // Keep an active gesture structurally stable at identity. For
        // decoration alone, add a target only while transformed, or a
        // transparent overlay at rest would intercept the button behind it.
        // One that fingers are on stays until they lift: a pointer node that
        // goes in the middle of a touch's path cancels every gesture below it,
        // such as the drag that just brought this view back to its place.
        if (transform) {
            m = if (dragID.isNotEmpty() || magnifyID.isNotEmpty()) m.pointerInput(Unit) {}
            else m.composed {
                val moved by remember(layer) {
                    derivedStateOf {
                        GestureLayers.moved(layer.offsetX, layer.offsetY, layer.scale, layer.rotation)
                    }
                }
                var touched by remember { mutableStateOf(false) }
                if (moved || touched) Modifier.pointerInput(Unit) {
                    awaitEachGesture {
                        awaitFirstDown(requireUnconsumed = false)
                        touched = true
                        try {
                            while (awaitPointerEvent().changes.any { it.pressed }) {}
                        } finally {
                            touched = false
                        }
                    }
                } else Modifier
            }
        }
    }
    // A drag and/or a pinch (`.gesture`), reported as SwiftUI's
    // simultaneous gesture sees them: the translation and the magnification
    // since the fingers went down.
    if (dragID.isNotEmpty() || magnifyID.isNotEmpty()) {
        m = m.guestGestures(
            events, dragID, magnifyID, from = n.params.has("dragAt"),
            inWindow = n.params.str("dragSpace") == "global", atOnce = n.params.str("dragMin") == "0")
    }
    // A long press: "press:1", "fire" after lpMin seconds held within
    // lpDist, "press:0" when it lifts or strays.
    n.params.str("longPress")?.takeIf { it.isNotEmpty() }?.let { id ->
        val p = n.params
        m = m.guestLongPress(events, id, p.str("lpMin").toDoubleOrNull() ?: 0.5, p.str("lpDist").toFloatOrNull() ?: 10f)
    }
    // Accessibility: the label and value TalkBack reads, and
    // `.accessibilityElement(children:)` (merge the children into this node,
    // or replace them with its own description).
    n.params.let { p ->
        val label = p.str("a11yLabel").takeIf { p.has("a11yLabel") }
        val value = p.str("a11yValue").takeIf { p.has("a11yValue") }
        when {
            p.str("a11yHidden") == "1" -> m = m.clearAndSetSemantics { }
            p.str("a11yChildren") == "ignore" -> m = m.clearAndSetSemantics {
                label?.let { contentDescription = it }
                value?.let { stateDescription = it }
            }
            p.str("a11yChildren") == "combine" || label != null || value != null ->
                m = m.semantics(mergeDescendants = p.str("a11yChildren") == "combine") {
                    label?.let { contentDescription = it }
                    value?.let { stateDescription = it }
                }
        }
        // A disclosure group's own row says whether it is open.
        if (p.has("outline")) m = m.semantics { stateDescription = if (p.str("outline") == "1") "Expanded" else "Collapsed" }
        // A Toggle in the button style: a button that is on or off.
        if (p.has("buttonToggle")) m = m.semantics { toggleableState = ToggleableState(p.str("buttonToggle") == "1") }
        // `.isHeader`, `.accessibilityHeading`: a heading TalkBack can move
        // between (Compose's have no levels).
        if (p.has("a11yHeading") && p.str("a11yHidden") != "1") m = m.semantics { heading() }
        // `.accessibilityAdjustableAction` and `.accessibilityAction`: what
        // TalkBack may do with the node. Adjusting is offered as "Increase"
        // and "Decrease" custom actions (Compose has no adjustable role);
        // a named action under its name, the default action as the node's
        // click, escape as its dismiss. Other kinds have no Android action.
        val adjustID = p.str("a11yAdjust")
        val actions = p.str("a11yActions").lines().filter { it.isNotEmpty() }.mapNotNull { line ->
            val tab = line.indexOf('\t')
            if (tab < 0) null else line.substring(0, tab) to line.substring(tab + 1)
        }
        if (adjustID.isNotEmpty() || actions.isNotEmpty()) {
            m = m.semantics {
                val custom = mutableListOf<CustomAccessibilityAction>()
                if (adjustID.isNotEmpty()) {
                    custom += CustomAccessibilityAction("Increase") { events.send(adjustID, "increment"); true }
                    custom += CustomAccessibilityAction("Decrease") { events.send(adjustID, "decrement"); true }
                }
                for ((id, kind) in actions) {
                    when {
                        kind.startsWith("named:") ->
                            custom += CustomAccessibilityAction(kind.removePrefix("named:")) { events.send(id, ""); true }
                        kind == "default" -> onClick { events.send(id, ""); true }
                        kind == "escape" -> dismiss { events.send(id, ""); true }
                    }
                }
                if (custom.isNotEmpty()) customActions = custom
            }
        }
        // `.accessibilityIdentifier`: a test tag, which UI Automator reads as
        // the node's resource-id (as XCUITest reads the identifier and the
        // web's tests data-testid).
        p.str("a11yId").takeIf { it.isNotEmpty() }?.let { id ->
            m = m.semantics {
                testTagsAsResourceId = true
                testTag = id
            }
        }
    }
    // `.zIndex` (over its siblings) and `.blur(radius:)`.
    n.params.str("z")?.toFloatOrNull()?.let { m = m.zIndex(it) }
    n.params.str("blur")?.toFloatOrNull()?.let { if (it > 0) m = m.blur(it.dp) }
    // A Form's parts in Material's metrics: its rows a list item's 56dp at
    // the least, its groups' corners the large shape's.
    val formRole = n.params.str("form") ?: ""
    if (formRole == "row") m = m.defaultMinSize(minHeight = 56.dp)
    if (n.expandW) m = m.fillMaxWidth()
    if (n.expandH) m = m.fillMaxHeight()
    n.width?.let { m = m.width(it.dp) }
    n.height?.let { m = m.height(it.dp) }
    // Finite frame bounds (`.frame(minWidth:maxWidth:minHeight:maxHeight:)`,
    // the minW/maxW/minH/maxH params): the flexible frame clamped to them, as
    // SwiftUI and the other hosts do. A vertical scroll so capped (a composer's
    // suggestions) is measured within its cap; unbounded, Compose refuses it.
    n.params.let { p ->
        fun bound(key: String) = p.str(key).toFloatOrNull()?.dp ?: Dp.Unspecified
        if (p.has("minW") || p.has("maxW")) m = m.widthIn(min = bound("minW"), max = bound("maxW"))
        if (p.has("minH") || p.has("maxH")) m = m.heightIn(min = bound("minH"), max = bound("maxH"))
    }
    // `.aspectRatio(_:contentMode:)`: width from height or the reverse.
    n.params.str("aspect")?.toDoubleOrNull()?.let { ratio ->
        if (ratio > 0) m = m.aspectRatio(ratio.toFloat(), matchHeightConstraintsFirst = n.params.str("aspectMode") == "fill")
    }
    // (Not of what a circle around it already cuts: "radiusOf" "outer", nor a
    // `.shadow`'s, which is its silhouette's: "shadow".)
    val radius = if (formRole == "card") 20.0 else if (n.params.str("radiusOf").let { it == "outer" || it == "shadow" }) 0.0 else n.radius.orElse(0.0)
    val shape = if (clipsToCircle(n)) InscribedCircle else RoundedCornerShape(radius.dp)
    // The shadow of what is drawn: a transparent box casts none (its
    // silhouette would read as a grey panel).
    if (n.shadowRadius != null) castingShape(node)?.let { (cast, opacity) -> m = m.castShadow(n, cast, opacity) }
    // `.clipped()` has no corners to round. A shape's own radius is for its
    // outline, half of which is drawn past its edge: it cuts nothing.
    val outlined = n.kind == "shape" && colorOf(n, "stroke") != null
    if ((radius > 0 && !outlined) || n.params.str("clip") == "1") m = m.clip(shape)
    colorOf(n, "bg")?.let { m = m.background(it, shape) }
    val kind = n.kind
    if (kind != "shape" && kind != "gradient") {
        // Gradient backgrounds (`.background(LinearGradient…)`); gradient
        // *nodes* paint themselves with their own shape in IsoNode.
        val brush = gradientBrush(n, density)
        if (n.gradient.contains("\"material\"")) {
            // A `Material` fill behind a view: opaque here (Material has no
            // blur, and the web's translucent tint would leave the content
            // under it legible), with a hairline. (A dark tint is the dark
            // scheme's.)
            val tint = (brush as? androidx.compose.ui.graphics.SolidColor)?.value ?: Color.Gray
            val dark = tint.red + tint.green + tint.blue < 1.5f
            m = m.background(tint.copy(alpha = 1f), shape)
            m = m.border(1.dp, if (dark) Color.White.copy(alpha = 0.14f) else Color.Black.copy(alpha = 0.08f), shape)
        } else {
            brush?.let { m = m.background(it, shape) }
        }
    }
    // (A disabled button takes no press, and shows none.)
    n.tap.takeIf { it.isNotEmpty() && n.params.str("disabled") != "1" }?.let { id ->
        m = if ((n.params.str("tapCount") ?: "") == "2") {
            // `onTapGesture(count: 2)`: a double tap.
            m.doubleTap(id, events, n.params.str("tapAt"))
        } else if (n.params.has("tapAt")) {
            // A tap that is told where it was (`SpatialTapGesture`).
            m.placedTap(id, events, inWindow = n.params.str("tapAt") == "global")
        } else if (n.params.str("contentShape").isNotEmpty()) {
            // `.contentShape`: the press shows, and lands, only inside it.
            m.shapedPress(
                id, events, n.params.str("contentShape"), plain = n.params.str("button") == "plain", press = n.params.str("press"))
        } else if (n.params.str("press").isNotEmpty()) {
            // An app's style that shows its press itself: told, no ripple.
            m.reportedPress(id, n.params.str("press"), events)
        } else if (n.params.str("button") == "plain") {
            // `.buttonStyle(.plain)`: no ripple, the label dimmed while
            // pressed, as Apple's plain button highlights.
            m.plainPress(id, events)
        } else {
            // A ripple (MaterialTheme's) inside the node's own shape: a
            // corner radius clips it above, the clip it holds here.
            heldClip(node)?.let { m.clippedPress(id, events, it) } ?: m.clickable { events.send(id, "") }
        }
    }
    val p = n.padding
    if (p != null) {
        m = m.padding(
            top = p.getOrElse(0) { 0.0 }.dp,
            start = p.getOrElse(1) { 0.0 }.dp,
            bottom = p.getOrElse(2) { 0.0 }.dp,
            end = p.getOrElse(3) { 0.0 }.dp,
        )
    }
    val x = n.params.str("posX").toFloatOrNull()
    val y = n.params.str("posY").toFloatOrNull()
    if (x != null && y != null) m = m.centredAt(x, y)
    return m
}

/** What a node with a shadow casts it with: the filled box, shape or picture
 *  that is all of it, and how opaque its fill is. `.shadow` is a box round
 *  the view, and other modifiers' boxes may lie between. Null where nothing
 *  in it is as large as it is (words, a symbol, several views in a row). */
private fun castingShape(node: UNode): Pair<androidx.compose.ui.graphics.Shape, Float>? {
    var at = node
    repeat(8) {
        val n = at.attrs
        val rounded = if (clipsToCircle(n)) InscribedCircle else RoundedCornerShape(n.radius.orElse(0.0).dp)
        val moved = at !== node && (n.hasTransform() || n.hasOpacity())
        if (moved) return null
        if (n.gradient.isNotEmpty() || n.bg != null || n.fill != null) {
            val shape = when {
                n.kind != "shape" && n.kind != "gradient" -> rounded
                n.params.str("path").isNotEmpty() -> pathShape(n.params.str("path"), true)
                n.shape == "circle" -> InscribedCircle
                n.shape == "capsule" -> RoundedCornerShape(50)
                else -> rounded
            }
            return shape to (if (n.gradient.isNotEmpty()) 1f else colorOf(n, if (n.fill != null) "fill" else "bg")?.alpha ?: 1f)
        }
        if (n.kind == "image") return (if (n.fit) FittedPicture(n) else rounded) to 1f
        if (n.kind != "box" || n.padding != null) return null
        val inside = at.children.singleOrNull { it.attrs.params.str("layer").isEmpty() } ?: return null
        // A picture or a filled box in a rounded clip is as round as the clip.
        if (n.radius.orElse(0.0) > 0 && at !== node) return if (castingShape(inside) != null) rounded to 1f else null
        // In a frame of its own size, only what fills it is as large.
        val framed = n.width != null || n.height != null || n.expandW || n.expandH
        val c = inside.attrs
        if (framed && !(c.kind == "shape" || c.kind == "gradient" || c.kind == "image") &&
            !((n.width == null || c.width == n.width) && (n.height == null || c.height == n.height) &&
                (!n.expandW || c.expandW) && (!n.expandH || c.expandH))) return null
        at = inside
    }
    return null
}

/** `.clipShape(Circle())` (the "clipShape" param beside the radius): cut to
 *  the largest circle in the middle of it, where the radius alone would leave
 *  a capsule in a frame that isn't square. */
private fun clipsToCircle(n: NodeAttrs): Boolean = n.radius.orElse(0.0) > 0 && n.params.str("clipShape") == "circle"

/** The shape of the rounded clip that is all `node` holds: a tap lands in
 *  its corners, its ripple doesn't show there. */
private fun heldClip(node: UNode): androidx.compose.ui.graphics.Shape? {
    if (node.attrs.padding != null) return null
    val n = node.children.singleOrNull()?.attrs ?: return null
    if (n.kind != "box" || n.params.str("clip") != "1" || n.hasTransform()) return null
    val radius = n.radius.orElse(0.0)
    return if (radius <= 0) null else if (clipsToCircle(n)) InscribedCircle else RoundedCornerShape(radius.dp)
}

/** A picture that keeps its proportions, in the middle of the frame it may
 *  not fill; nothing until it has loaded. */
private class FittedPicture(private val n: NodeAttrs) : androidx.compose.ui.graphics.Shape {
    override fun createOutline(
        size: androidx.compose.ui.geometry.Size,
        layoutDirection: androidx.compose.ui.unit.LayoutDirection,
        density: androidx.compose.ui.unit.Density,
    ): androidx.compose.ui.graphics.Outline {
        // Read, so that who draws this draws again as a picture loads.
        @Suppress("UNUSED_VARIABLE") val tick = ComposeTreeState.imageTick.value
        val picture = HostServices.imageBitmap(n.src, n.remote)
            ?: return androidx.compose.ui.graphics.Outline.Rectangle(androidx.compose.ui.geometry.Rect.Zero)
        val scale = minOf(size.width / picture.width, size.height / picture.height)
        val fitted = androidx.compose.ui.geometry.Size(picture.width * scale, picture.height * scale)
        val corner = with(density) { n.radius.orElse(0.0).dp.toPx() }.coerceAtMost(fitted.minDimension / 2)
        return androidx.compose.ui.graphics.Outline.Rounded(
            androidx.compose.ui.geometry.RoundRect(
                androidx.compose.ui.geometry.Rect(
                    Offset((size.width - fitted.width) / 2, (size.height - fitted.height) / 2), fitted),
                androidx.compose.ui.geometry.CornerRadius(corner)))
    }
}

/** `.shadow`: the silhouette blurred, in the shadow's colour and at its
 *  offset, behind the node. A blur drawn by the GPU needs Android 9; before
 *  it, Material's elevation, which has a colour and a place of its own. */
private fun Modifier.castShadow(n: NodeAttrs, shape: androidx.compose.ui.graphics.Shape, opacity: Float): Modifier {
    val c = n.shadowColor ?: return this
    val radius = n.shadowRadius.orElse(0.0)
    if (android.os.Build.VERSION.SDK_INT < 28) return shadow((radius / 2).dp, shape, clip = false)
    return drawWithCache {
        val outline = shape.createOutline(size, layoutDirection, this)
        val paint = androidx.compose.ui.graphics.Paint().apply { color = Color(c[0], c[1], c[2], c[3] * opacity) }
        // The radius is the blur's deviation, which Skia makes of a mask
        // filter's radius by these two numbers.
        val blur = (radius.dp.toPx() - 0.5f) / 0.57735f
        if (blur > 0) paint.asFrameworkPaint().maskFilter =
            android.graphics.BlurMaskFilter(blur, android.graphics.BlurMaskFilter.Blur.NORMAL)
        val x = n.shadowX.dp.toPx()
        val y = n.shadowY.dp.toPx()
        onDrawBehind {
            drawIntoCanvas {
                it.save()
                it.translate(x, y)
                it.drawOutline(outline, paint)
                it.restore()
            }
        }
    }
}

/** `.position`: the content at its own size, its centre at (x, y) in points,
 *  in a box that takes all the room it is offered. */
private fun Modifier.centredAt(x: Float, y: Float): Modifier = layout { measurable, constraints ->
    val placeable = measurable.measure(constraints.copy(minWidth = 0, minHeight = 0))
    val width = if (constraints.hasBoundedWidth) constraints.maxWidth else constraints.constrainWidth(placeable.width)
    val height = if (constraints.hasBoundedHeight) constraints.maxHeight else constraints.constrainHeight(placeable.height)
    layout(width, height) {
        placeable.place(
            (x.dp.toPx() - placeable.width / 2f).roundToInt(),
            (y.dp.toPx() - placeable.height / 2f).roundToInt())
    }
}

private const val RADIANS_TO_DEGREES = (180.0 / Math.PI).toFloat()

private fun children(n: UNode): List<UNode> = n.children

private fun alignH(n: NodeAttrs): Alignment.Horizontal = when (n.alignH) {
    "leading" -> Alignment.Start
    "trailing" -> Alignment.End
    else -> Alignment.CenterHorizontally
}

/** Whether a stack child takes a share of the leftover space along the
 *  stack's axis: a spacer, a scroll view, or an `.infinity` frame (expand),
 *  or a container holding one (a List inside a ScrollViewReader or a
 *  padding box is as greedy as the List) — not a node that is merely
 *  flexible because a shape sits inside it. The encoder's grow flag marks
 *  the subtrees worth looking into. */
private fun greedyChild(c: UNode, vertical: Boolean): Boolean {
    val j = c.attrs
    val kind = j.kind
    if (kind == "spacer") return true
    // `.fixedSize()`: its own size, whatever is left.
    if (j.params.str("fixed").contains(if (vertical) "v" else "h")) return false
    if (kind == "scroll") return j.axis == (if (vertical) "v" else "h") || j.let { if (vertical) it.expandH else it.expandW }
    if (j.let { if (vertical) it.expandH else it.expandW }) return true
    if (j.height != null && vertical || j.width != null && !vertical) return false
    // A ViewThatFits is as greedy as the view it chooses. That is its first
    // when that one has no size of its own, a navigation stack: it always
    // fits. (Which other is chosen, only its layout knows.)
    if (j.params.has("fits")) return c.children.firstOrNull()?.let { it.attrs.view == "navstack" && greedyChild(it, vertical) } == true
    if (!j.let { if (vertical) it.growH else it.growW }) return false
    // A line is as long as its stack is across.
    if (kind == "divider") return true
    // A GeometryReader takes all it is offered, on both axes.
    if (c.holdsReader) return true
    // (So does a picture that stretches or covers it.)
    if (kind == "image") return true
    if (kind != "box" && kind != "stack") return false
    return c.children.any { child ->
        child.attrs.params.has("layer") != true && greedyChild(child, vertical)
    }
}

/** A divider in a row: it grows down, not across. */
private fun isUpright(line: NodeAttrs): Boolean = line.growH && !line.growW

/** Whether `c` is a row's line, in its modifiers' boxes or not. */
private fun holdsUpright(c: UNode): Boolean {
    var at = c
    while (at.attrs.kind == "box" && at.attrs.height == null) at = at.children.singleOrNull { !it.attrs.params.has("layer") } ?: return false
    return at.attrs.kind == "divider" && isUpright(at.attrs)
}

/** Whether a grid's cell takes the room its row and column can give it: a
 *  greedy view, and a shape too, which a stack's rule leaves out. */
private fun flexibleCell(c: UNode, vertical: Boolean): Boolean {
    if (greedyChild(c, vertical)) return true
    val j = c.attrs
    if (j.params.str("fixed").contains(if (vertical) "v" else "h")) return false
    if (j.height != null && vertical || j.width != null && !vertical) return false
    if (!j.let { if (vertical) it.growH else it.growW }) return false
    if (j.kind == "shape" || j.kind == "gradient") return true
    if (j.kind != "box" && j.kind != "stack") return false
    return c.children.any { child -> !child.attrs.params.has("layer") && flexibleCell(child, vertical) }
}

/**
 * SwiftUI's HStack layout, not Compose's Row: the least flexible children
 * (a short label) take their size first, wrapping text takes what is left,
 * and spacers / greedy children share the remainder last — so a long
 * address next to a trailing tag wraps instead of pushing the tag out.
 */
/** One line cut at its head or in its middle (`.truncationMode`; a path
 *  reads "…/Developer/visor"): Compose 1.7 ellipsizes only at the end, so
 *  what is kept is measured, the most of the words that fit beside the
 *  ellipsis in the width there is. A layout of its own, not a
 *  BoxWithConstraints: a stack asks its children's intrinsic widths, which
 *  a subcomposition cannot answer (the app stopped there). Its least width
 *  is the ellipsis's, so a row gives it what is left, as SwiftUI does. */
@Composable
private fun EllipsizedLine(text: String, m: Modifier, style: TextStyle, mode: String) {
    val measurer = rememberTextMeasurer()
    val drawn = remember { mutableStateOf<TextLayoutResult?>(null) }
    val policy = remember(text, style, mode, measurer) {
        fun line(s: String) = measurer.measure(s, style, maxLines = 1, softWrap = false)
        // Never half a surrogate pair at a cut.
        fun tail(n: Int) = text.takeLast(n).let { if (it.firstOrNull()?.isLowSurrogate() == true) it.drop(1) else it }
        fun head(n: Int) = text.take(n).let { if (it.lastOrNull()?.isHighSurrogate() == true) it.dropLast(1) else it }
        fun cut(keep: Int) = if (mode == "head") "…" + tail(keep) else head((keep + 1) / 2) + "…" + tail(keep / 2)
        fun fit(max: Int): TextLayoutResult {
            val full = line(text)
            if (max == Constraints.Infinity || full.size.width <= max) return full
            var low = 0
            var high = text.length - 1
            while (low < high) {
                val mid = (low + high + 1) / 2
                if (line(cut(mid)).size.width <= max) low = mid else high = mid - 1
            }
            return line(cut(low))
        }
        object : MeasurePolicy {
            override fun MeasureScope.measure(measurables: List<Measurable>, constraints: Constraints): MeasureResult {
                val result = fit(constraints.maxWidth)
                drawn.value = result
                return layout(
                    result.size.width.coerceIn(constraints.minWidth, constraints.maxWidth),
                    result.size.height.coerceIn(constraints.minHeight, constraints.maxHeight),
                ) {}
            }
            override fun IntrinsicMeasureScope.minIntrinsicWidth(measurables: List<IntrinsicMeasurable>, height: Int) =
                line("…").size.width
            override fun IntrinsicMeasureScope.maxIntrinsicWidth(measurables: List<IntrinsicMeasurable>, height: Int) =
                line(text).size.width
            override fun IntrinsicMeasureScope.minIntrinsicHeight(measurables: List<IntrinsicMeasurable>, width: Int) =
                line(text).size.height
            override fun IntrinsicMeasureScope.maxIntrinsicHeight(measurables: List<IntrinsicMeasurable>, width: Int) =
                line(text).size.height
        }
    }
    Layout(
        content = {},
        modifier = m
            .semantics { this.text = AnnotatedString(text) }
            .drawBehind { drawn.value?.let { drawText(it) } },
        measurePolicy = policy,
    )
}

/** Whether a view is as wide as it is, however little its row has: a frame of
 *  a width, a picture of its own size, and either in padding or a background. */
private fun rigidWidth(c: UNode): Boolean {
    val j = c.attrs
    if (j.width != null) return true
    if (j.kind == "image") return !j.resizable
    if (j.kind != "box" || j.params.has("maxW") || j.expandW) return false
    val content = c.children.filter { !it.attrs.params.has("layer") }
    return content.size == 1 && rigidWidth(content[0])
}

/** A symbol of the font size `points` stands on a line of text as a capital of
 *  that size does, half of it above its middle (a capital is 0.7046 of the
 *  size in San Francisco, and a symbol is centred on it). */
private fun Modifier.onCapitalsLine(points: Double): Modifier = layout { measurable, constraints ->
    val placeable = measurable.measure(constraints)
    val line = (placeable.height / 2f + (points * 0.3523).dp.toPx()).roundToInt()
    layout(placeable.width, placeable.height, mapOf(FirstBaseline to line, LastBaseline to line)) { placeable.place(0, 0) }
}

@Composable
private fun IsoHStack(n: UNode, m: Modifier, bw: Boolean, bh: Boolean) {
    val j = n.attrs
    // Wider than its room for a picture of its own size (RigidFrame has the
    // frames'), it lies over the edges as its parent aligns it.
    val overflow = (LocalOverflowAlignment.current as? androidx.compose.ui.BiasAlignment)?.horizontalBias ?: 0f
    val spacingPx = with(LocalDensity.current) { j.spacing.orElse(8.0).dp.roundToPx() }
    val vertical = j.alignV
    val children = n.children
    val greedy = children.map { c -> greedyChild(c, vertical = false) && bw }
    val upright = children.map { c -> holdsUpright(c) }
    val rigid = children.map { rigidWidth(it) }
    Layout(
        content = {
            CompositionLocalProvider(LocalOverflowAlignment provides boxAlign(j)) {
                for ((i, c) in children.withIndex()) key(childKey(c, i)) { IsoNode(c, Modifier, bw, bh) }
            }
        },
        modifier = m,
    ) { measurables, constraints ->
        val count = measurables.size
        val gaps = if (count > 1) spacingPx * (count - 1) else 0
        val bounded = constraints.hasBoundedWidth
        var remaining = if (bounded) (constraints.maxWidth - gaps).coerceAtLeast(0) else Int.MAX_VALUE
        val placeables = arrayOfNulls<Placeable>(count)
        val childHeight = if (constraints.hasBoundedHeight) constraints.maxHeight else Constraints.Infinity
        // A spacer's minimum length is held back from everything else, as in
        // SwiftUI: a bubble after Spacer(minLength: 60) wraps 60 short of
        // the edge whether or not other greedy children share the row.
        val spacers = (0 until count).filter { greedy[it] && children[it].attrs.kind == "spacer" }
        val held = if (bounded) spacers.sumOf { children[it].attrs.min.orElse(0.0).dp.roundToPx() }.coerceAtMost(remaining) else 0
        remaining -= held
        // With no height to fill, a line is as tall as the views beside it:
        // measured last, its width held back.
        val lines = if (constraints.hasBoundedHeight) emptyList() else (0 until count).filter { upright[it] && !greedy[it] }
        if (bounded) remaining = (remaining - lines.sumOf { measurables[it].maxIntrinsicWidth(childHeight) }).coerceAtLeast(0)
        // Fixed and wrapping children: the higher `.layoutPriority` first
        // (offered what the lower ones' minimums leave), and within one
        // priority the least flexible first.
        val priority = children.map { it.attrs.params.str("layoutPriority")?.toDoubleOrNull() ?: 0.0 }
        val flexible = (0 until count).filter { !greedy[it] && it !in lines }.sortedWith(
            compareByDescending<Int> { priority[it] }.thenBy { if (rigid[it]) 0 else 1 }.thenBy { i ->
                val mm = measurables[i]
                mm.maxIntrinsicWidth(childHeight) - mm.minIntrinsicWidth(childHeight)
            })
        val minimum = (0 until count).map { if (greedy[it]) 0 else measurables[it].minIntrinsicWidth(childHeight) }
        // When the children with an ideal width (text, a fixed frame) all fit
        // at it, each is offered that, as SwiftUI's HStack does, and those
        // with none (a shape, which takes what it is offered) then share
        // what is left. Shared out a fair part each, a word longer than its
        // part (a "Semibold" third in a row of five weights) broke in the
        // middle though the row had room to spare.
        val ideal = (0 until count).map { if (greedy[it]) 0 else measurables[it].maxIntrinsicWidth(childHeight) }
        val sized = flexible.filter { ideal[it] > 0 }
        val allFit = bounded && sized.sumOf { ideal[it] } <= remaining
        val order = if (allFit) sized + flexible.filter { ideal[it] == 0 } else flexible
        for ((at, i) in order.withIndex()) {
            val later = order.drop(at + 1)
            val reserved = later.filter { priority[it] < priority[i] }.sumOf { minimum[it] }
            val peers = 1 + later.count { priority[it] == priority[i] && !(allFit && ideal[it] > 0) }
            val share = if (allFit && ideal[i] > 0) ideal[i]
                else if (bounded) ((remaining - reserved).coerceAtLeast(0) / peers) else Int.MAX_VALUE
            val proposal = maxOf(share, if (rigid[i]) minimum[i] else children[i].rigid?.width?.dp?.roundToPx() ?: 0)
            val pl = measurables[i].measure(Constraints(0, if (bounded) proposal.coerceAtLeast(0) else Constraints.Infinity, 0, childHeight))
            placeables[i] = pl
            if (bounded) remaining = (remaining - pl.width).coerceAtLeast(0)
        }
        // Greedy children share what is left, spacers last: as in SwiftUI a
        // spacer yields to any other greedy child, keeping only its minimum
        // length (a bubble whose column holds a trailing Spacer beside a
        // leading Spacer(minLength: 60) spans all but 60, not half).
        val greedyIndices = (0 until count).filter { greedy[it] }
        val others = greedyIndices - spacers.toSet()
        fun share(indices: List<Int>) {
            if (indices.isEmpty()) return
            val each = if (bounded) remaining / indices.size else 0
            for (i in indices) {
                val pl = measurables[i].measure(Constraints(if (bounded) each else 0, if (bounded) each else Constraints.Infinity, 0, childHeight))
                placeables[i] = pl
            }
            if (bounded) remaining = (remaining - each * indices.size).coerceAtLeast(0)
        }
        share(others)
        remaining += held
        share(spacers)
        if (lines.isNotEmpty()) {
            val tall = placeables.maxOfOrNull { it?.height ?: 0 }?.takeIf { it > 0 } ?: 10.dp.roundToPx()
            for (i in lines) placeables[i] = measurables[i].measure(Constraints(0, constraints.maxWidth, 0, tall))
        }
        val width = if (constraints.hasBoundedWidth && (greedyIndices.isNotEmpty() || j.growW)) constraints.maxWidth
            else (placeables.sumOf { it?.width ?: 0 } + gaps).coerceIn(constraints.minWidth, constraints.maxWidth)
        // `.firstTextBaseline`, `.lastTextBaseline`: how far down each child's
        // line of text is. One without text stands on it.
        val line = when (j.params.str("alignBaseline")) { "first" -> FirstBaseline; "last" -> LastBaseline; else -> null }
        val depths = line?.let { guide ->
            placeables.map { pl -> pl?.let { p -> p[guide].takeIf { it > -NO_LINE / 2 && it < NO_LINE / 2 } ?: p.height } ?: 0 }
        }
        val above = depths?.maxOrNull() ?: 0
        val content = if (depths == null) placeables.maxOfOrNull { it?.height ?: 0 } ?: 0
            else above + (depths.indices.maxOfOrNull { (placeables[it]?.height ?: 0) - depths[it] } ?: 0)
        val height = content.coerceIn(constraints.minHeight, constraints.maxHeight)
        val beyond = placeables.sumOf { it?.width ?: 0 } + gaps - width
        layout(width, height) {
            var x = if (beyond > 0) -(beyond * (1 + overflow) / 2).roundToInt() else 0
            for (i in 0 until count) {
                val pl = placeables[i] ?: continue
                val y = when {
                    depths != null -> (height - content) / 2 + above - depths[i]
                    vertical == "top" -> 0
                    vertical == "bottom" -> height - pl.height
                    else -> (height - pl.height) / 2
                }
                pl.placeRelative(x, y)
                x += pl.width + spacingPx
            }
        }
    }
}

/**
 * SwiftUI's `Grid`: every `GridRow`'s cells in columns shared by all rows.
 * A column is as wide as its widest cell when the grid fits; otherwise each
 * starts at its narrowest (the longest word of its text) and the rest of the
 * width is shared in proportion to how much wider each would like to be — a
 * browser's automatic table layout — so text wraps and its row grows taller.
 * The width and the height left over go to the columns and rows with a cell
 * that takes what it is offered (a navigation stack, a colour), in equal
 * parts: such a cell has no width of its own, and was drawn 0 wide.
 * Lines that are not rows (a divider) span the columns.
 */
@Composable
private fun IsoGrid(n: UNode, m: Modifier, bw: Boolean, bh: Boolean) {
    val j = n.attrs
    val columns = j.params.str("grid")?.toIntOrNull()?.coerceAtLeast(1) ?: 1
    val lines = n.children
    val isRow = lines.map { it.attrs.params.str("gridRow") == "1" }
    val density = LocalDensity.current
    val firstRow = lines.indices.firstOrNull { isRow[it] }
    val hSpacing = with(density) { (firstRow?.let { lines[it].attrs.spacing.orElse(8.0) } ?: 8.0).dp.roundToPx() }
    val vSpacing = with(density) { j.spacing.orElse(8.0).dp.roundToPx() }
    // (line, column) per composed child; column -1 for a line spanning them all.
    val slots = buildList {
        for ((index, line) in lines.withIndex()) {
            if (isRow[index]) for (column in line.children.indices) add(index to column) else add(index to -1)
        }
    }
    val cells = slots.map { (index, column) -> if (column < 0) lines[index] else lines[index].children[column] }
    val flexibleW = cells.map { bw && flexibleCell(it, vertical = false) }
    val flexibleH = cells.map { bh && flexibleCell(it, vertical = true) }
    val flexibleColumns = (0 until columns).filter { c -> slots.indices.any { slots[it].second == c && flexibleW[it] } }
    val flexibleLines = lines.indices.filter { index -> slots.indices.any { slots[it].first == index && flexibleH[it] } }
    Layout(
        content = {
            for ((index, column) in slots) key(index, column) {
                val node = if (column < 0) lines[index] else lines[index].children[column]
                IsoNode(node, Modifier, bw, bh)
            }
        },
        modifier = m,
    ) { measurables, constraints ->
        val narrowest = IntArray(columns)
        val widest = IntArray(columns)
        for ((k, slot) in slots.withIndex()) {
            val column = slot.second
            if (column !in 0 until columns) continue
            narrowest[column] = maxOf(narrowest[column], measurables[k].minIntrinsicWidth(Constraints.Infinity))
            widest[column] = maxOf(widest[column], measurables[k].maxIntrinsicWidth(Constraints.Infinity))
        }
        val gaps = hSpacing * (columns - 1)
        val widths = widest.copyOf()
        val wanted = widest.sum()
        if (constraints.hasBoundedWidth) {
            val offered = (constraints.maxWidth - gaps).coerceAtLeast(0)
            if (wanted > offered) {
                val least = narrowest.sum()
                for (c in 0 until columns) {
                    widths[c] = if (least >= offered) narrowest[c]
                        else narrowest[c] + ((widest[c] - narrowest[c]).toLong() * (offered - least) / (wanted - least)).toInt()
                }
            } else if (flexibleColumns.isNotEmpty()) {
                val left = offered - wanted
                for ((at, c) in flexibleColumns.withIndex()) {
                    widths[c] += left / flexibleColumns.size + if (at < left % flexibleColumns.size) 1 else 0
                }
            }
        }
        val gridWidth = widths.sum() + gaps
        val placeables = arrayOfNulls<Placeable>(slots.size)
        val lineHeights = IntArray(lines.size)
        fun measure(index: Int, room: Int) {
            for ((k, slot) in slots.withIndex()) {
                if (slot.first != index) continue
                val column = slot.second
                val width = if (column < 0) gridWidth else if (column < columns) widths[column] else 0
                val pl = measurables[k].measure(Constraints(
                    if (column >= 0 && flexibleW[k] && constraints.hasBoundedWidth) width else 0, width,
                    if (flexibleH[k] && room != Constraints.Infinity) room else 0, room))
                placeables[k] = pl
                lineHeights[index] = maxOf(lineHeights[index], pl.height)
            }
        }
        val lineGaps = vSpacing * (lines.size - 1).coerceAtLeast(0)
        val sharing = if (constraints.hasBoundedHeight) flexibleLines else emptyList()
        for (index in lines.indices) if (index !in sharing) measure(index, Constraints.Infinity)
        val left = (constraints.maxHeight - lineGaps - lineHeights.sum()).coerceAtLeast(0)
        for (index in sharing) measure(index, left / sharing.size)
        val height = lineHeights.sum() + lineGaps
        val width = gridWidth.coerceIn(constraints.minWidth, constraints.maxWidth)
        layout(width, height.coerceIn(constraints.minHeight, constraints.maxHeight)) {
            val tops = IntArray(lines.size)
            var y = 0
            for (index in lines.indices) { tops[index] = y; y += lineHeights[index] + vSpacing }
            for ((k, slot) in slots.withIndex()) {
                val (index, column) = slot
                val pl = placeables[k] ?: continue
                val line = lines[index].attrs
                val slotWidth = if (column < 0) gridWidth else widths.getOrElse(column) { 0 }
                val left = if (column < 0) 0 else (0 until column).sumOf { widths[it] + hSpacing }
                val alignH = if (column < 0) j.alignH else line.alignH
                val alignV = line.alignV
                val x = left + when (alignH) { "leading" -> 0; "trailing" -> slotWidth - pl.width; else -> (slotWidth - pl.width) / 2 }
                val dy = when (alignV) { "top" -> 0; "bottom" -> lineHeights[index] - pl.height; else -> (lineHeights[index] - pl.height) / 2 }
                pl.placeRelative(x, tops[index] + dy)
            }
        }
    }
}

/** SwiftUI's circle: the largest its box holds, in the middle of it.
 *  (Compose's `CircleShape` is a capsule in a box that isn't square.) */
private val InscribedCircle = object : androidx.compose.ui.graphics.Shape {
    override fun createOutline(
        size: androidx.compose.ui.geometry.Size,
        layoutDirection: androidx.compose.ui.unit.LayoutDirection,
        density: androidx.compose.ui.unit.Density,
    ): androidx.compose.ui.graphics.Outline {
        val radius = size.minDimension / 2
        return androidx.compose.ui.graphics.Outline.Rounded(
            androidx.compose.ui.geometry.RoundRect(
                androidx.compose.ui.geometry.Rect(size.center, radius),
                androidx.compose.ui.geometry.CornerRadius(radius)))
    }
}

/** A shape node's `path` param (Shapes.swift: `M x y`, `L x y`, `Z`,
 *  `R x y w h`, `Q x y w h r`, `E x y w h`, in the unit square) as a Compose
 *  shape, scaled to the size it is given. */
/** A stroke of `widthPx` in the style a `StrokeStyle` other than the
 *  default sends ("cap,join,miter,phase,dash…", lengths in points): its
 *  caps, joins, miter limit and dashes. */
private fun strokeOf(style: String, widthPx: Float, density: Float): Stroke {
    val parts = style.split(",")
    if (parts.size < 4) return Stroke(width = widthPx)
    val cap = when (parts[0]) { "round" -> StrokeCap.Round; "square" -> StrokeCap.Square; else -> StrokeCap.Butt }
    val join = when (parts[1]) { "round" -> StrokeJoin.Round; "bevel" -> StrokeJoin.Bevel; else -> StrokeJoin.Miter }
    val miter = parts[2].toFloatOrNull() ?: 10f
    val phase = (parts[3].toFloatOrNull() ?: 0f) * density
    // An odd number of lengths repeats once, as Core Graphics does.
    val lengths = parts.drop(4).mapNotNull { it.toFloatOrNull() }.map { it * density }
        .let { if (it.size % 2 == 1) it + it else it }
    val dashes = if (lengths.isNotEmpty() && lengths.any { it > 0f })
        androidx.compose.ui.graphics.PathEffect.dashPathEffect(lengths.toFloatArray(), phase) else null
    return Stroke(width = widthPx, miter = miter, cap = cap, join = join, pathEffect = dashes)
}

private fun pathShape(text: String, ready: Boolean): androidx.compose.ui.graphics.Shape =
    androidx.compose.foundation.shape.GenericShape { size, _ ->
        if (ready) addPath(customPath(text, size.width, size.height))
    }

/** A shape's laid-out size as its host reports it on the ".pathsize" id and
 *  the core echoes it back as "pathFor": "<w>x<h>" in points, to a tenth. */
private fun pathSizeKey(widthPx: Float, heightPx: Float, density: Float): String =
    String.format(java.util.Locale.ROOT, "%.1fx%.1f", widthPx / density, heightPx / density)

/** An app's own shape's path (the `path` param: M/L/Z/R/Q/E in the unit
 *  square), scaled to `w`×`h`: open where the app left it open. (A
 *  GenericShape closes its path, right for a fill, not for a stroke.) */
private fun customPath(text: String, w: Float, h: Float): androidx.compose.ui.graphics.Path = androidx.compose.ui.graphics.Path().apply {
    val t = text.split(" ")
    var i = 0
    fun n(): Float = t[i++].toFloat()
    while (i < t.size) {
        when (t[i++]) {
            "M" -> moveTo(n() * w, n() * h)
            "L" -> lineTo(n() * w, n() * h)
            "Z" -> close()
            "R" -> { val x = n() * w; val y = n() * h; addRect(androidx.compose.ui.geometry.Rect(x, y, x + n() * w, y + n() * h)) }
            "Q" -> {
                val x = n() * w; val y = n() * h; val rw = n() * w; val rh = n() * h; val radius = n() * minOf(w, h)
                addRoundRect(androidx.compose.ui.geometry.RoundRect(x, y, x + rw, y + rh, androidx.compose.ui.geometry.CornerRadius(radius, radius)))
            }
            "E" -> { val x = n() * w; val y = n() * h; addOval(androidx.compose.ui.geometry.Rect(x, y, x + n() * w, y + n() * h)) }
            else -> return@apply
        }
    }
}

/** A bar item's place and colour, from the stack's per-item params:
 *  "leadingOffsets" ("x,y"), "leadingPaddings" ("top,leading,bottom,trailing")
 *  and "leadingColors" ("r,g,b,a"), or the trailing ones; "" where the item
 *  has none. */
private class BarItemStyle(val offset: List<Float>, val padding: List<Float>, val color: Color?)

private fun barItemStyles(p: Params, side: String): List<BarItemStyle> {
    fun entries(key: String) = p.str(side + key).split("\n").map { line -> line.split(",").mapNotNull { it.toFloatOrNull() } }
    val offsets = entries("Offsets")
    val paddings = entries("Paddings")
    val colors = entries("Colors")
    return (0 until maxOf(offsets.size, paddings.size, colors.size)).map { i ->
        val c = colors.getOrNull(i)
        BarItemStyle(
            offset = offsets.getOrNull(i)?.takeIf { it.size == 2 } ?: emptyList(),
            padding = paddings.getOrNull(i)?.takeIf { it.size == 4 } ?: emptyList(),
            color = if (c != null && c.size == 4) Color(c[0], c[1], c[2], c[3]) else null,
        )
    }
}

/** SwiftUI's `.padding` on a bar item: each edge widens (or, negative,
 *  narrows) its slot, and the item sits inside, as on Apple's bar. */
private fun Modifier.barItemPadding(top: Float, leading: Float, bottom: Float, trailing: Float): Modifier = layout { measurable, constraints ->
    val start = leading.dp.roundToPx()
    val end = trailing.dp.roundToPx()
    val above = top.dp.roundToPx()
    val below = bottom.dp.roundToPx()
    val placeable = measurable.measure(constraints.offset(-(start + end), -(above + below)))
    val width = constraints.constrainWidth((placeable.width + start + end).coerceAtLeast(0))
    val height = constraints.constrainHeight((placeable.height + above + below).coerceAtLeast(0))
    layout(width, height) { placeable.placeRelative(start, above) }
}

/** A toolbar item: its symbol as an icon button (named by its title), else
 *  its words. `style` moves it by its content's `.offset` (at placement,
 *  not moving the items beside it) and `.padding` (widening its slot), and
 *  tints it with its label's colour (the bar's when it has none). */
@Composable
private fun IsoBarItem(title: String, symbol: String, label: String, prominent: Boolean = false, disabled: Boolean = false,
                       menu: BarMenu? = null, onMenu: (Int) -> Unit = {}, font: String = "",
                       style: BarItemStyle? = null, onClick: () -> Unit) {
    val entry = if (symbol.isNotEmpty()) Symbols.named(symbol) else null
    // A toolbar Menu: the item opens Material's dropdown of its actions,
    // anchored to it; a choice is reported by its index.
    var expanded by remember { mutableStateOf(false) }
    val press = if (menu == null) onClick else ({ expanded = true })
    var place: Modifier = Modifier
    style?.padding?.takeIf { it.size == 4 && it.any { v -> v != 0f } }?.let { (top, leading, bottom, trailing) ->
        place = place.barItemPadding(top, leading, bottom, trailing)
    }
    style?.offset?.takeIf { it.size == 2 && (it[0] != 0f || it[1] != 0f) }?.let { (x, y) ->
        place = place.offset { IntOffset(x.dp.roundToPx(), y.dp.roundToPx()) }
    }
    // The label's colour over the button's (greyed as Material greys a
    // disabled button); the bar's own where the label has none.
    val tint = style?.color?.let { if (disabled) it.copy(alpha = it.alpha * 0.38f) else it }
    val tinted: @Composable (@Composable () -> Unit) -> Unit = { content ->
        if (tint != null) CompositionLocalProvider(LocalContentColor provides tint) { content() } else content()
    }
    Box(place) {
        // Material's: an icon button, or a text button with the words.
        if (entry != null) {
            val vector = remember(symbol, entry) { symbolVector(entry) }
            BarButton(onClick = press, icon = true, enabled = !disabled) { tinted { Icon(vector, contentDescription = label.ifEmpty { title }) } }
        } else if (font.isNotEmpty()) {
            // A title in the label's own typeface (`Font.custom`, "<family>\t<size>"):
            // an icon font's glyph as an icon button named by the item's label,
            // words as a text button in that face.
            val (family, size) = font.split("\t").let { it[0] to (it.getOrNull(1)?.toFloatOrNull() ?: 17f) }
            val weight = if (prominent) 700 else 500
            val face = textFontFamily(Params.of("family" to family), weight)
            val glyph = title.codePointCount(0, title.length) <= 2
            BarButton(onClick = press, icon = glyph, enabled = !disabled) {
                // Words stay on one line, as a bar's title does ("Log Out"
                // wrapped inside an icon button's 48 dp).
                tinted {
                    Text(title, fontFamily = face, fontSize = size.sp, maxLines = 1, softWrap = false,
                        modifier = if (glyph) Modifier.semantics { contentDescription = label.ifEmpty { title } } else Modifier)
                }
            }
        } else {
            BarButton(onClick = press, enabled = !disabled) {
                tinted { Text(title, fontWeight = if (prominent) FontWeight.Bold else FontWeight.Medium) }
            }
        }
        if (menu != null) IsoDropdown(expanded, menu.items, menu.layout, { expanded = false }) { onMenu(it.index) }
    }
}

private class BarMenu(val items: List<RowAction>, val layout: String)

/** Each bar item's menu, null for an item that isn't one ("leadingMenuItems"
 *  / "trailingMenuItems": its rows, and their layout after U+001D); from a
 *  guest before that param, the rows' titles ("leadingMenus"). */
private fun barMenus(p: Params, side: String): List<BarMenu?> {
    val whole = p.str(side + "MenuItems")
    if (whole.isNotEmpty()) return whole.split("\n").map { menu ->
        if (menu.isEmpty()) null else BarMenu(decodeRowActions(menu.substringBefore("\u001d")), menu.substringAfter("\u001d", ""))
    }
    return p.str(side + "Menus").split("\n").map { menu ->
        if (menu.isEmpty()) null else BarMenu(menu.split("\u001f").mapIndexed { i, title -> RowAction(i, title, "", false) }, "")
    }
}

private fun alignV(n: NodeAttrs): Alignment.Vertical = when (n.alignV) {
    "top" -> Alignment.Top
    "bottom" -> Alignment.Bottom
    else -> Alignment.CenterVertically
}

private fun boxAlign(n: NodeAttrs): Alignment {
    val h = n.alignH
    val v = n.alignV
    return when {
        v == "top" && h == "leading" -> Alignment.TopStart
        v == "top" && h == "trailing" -> Alignment.TopEnd
        v == "top" -> Alignment.TopCenter
        v == "bottom" && h == "leading" -> Alignment.BottomStart
        v == "bottom" && h == "trailing" -> Alignment.BottomEnd
        v == "bottom" -> Alignment.BottomCenter
        h == "leading" -> Alignment.CenterStart
        h == "trailing" -> Alignment.CenterEnd
        else -> Alignment.Center
    }
}

/**
 * Renders one serialized node.
 *
 * [boundedH]/[boundedW] track whether the incoming constraints are finite
 * along each axis: `Modifier.weight` is illegal under infinite constraints
 * (inside a scroll container), so greedy children fall back to wrap-content
 * there — the scroll axis provides the space instead.
 */
@Composable
fun IsoNode(
    n: UNode,
    extra: Modifier,
    boundedW: Boolean = true,
    boundedH: Boolean = true,
) {
    if (IsoStats.enabled) IsoStats.compositions++
    val events = LocalIsoEvents.current
    val j = n.attrs
    // `.textSelection`: the text inside is selectable (a SelectionContainer:
    // long press selects a range, with Copy) or not (DisableSelection), an
    // inner one overriding an outer one. The container takes the node's
    // place in its parent (its parent data, its weight); the node is drawn
    // inside it.
    val select = j.params.str("select") ?: ""
    if (select.isNotEmpty() && LocalSelectionApplied.current !== n) {
        CompositionLocalProvider(LocalSelectionApplied provides n) {
            if (select == "1") {
                SelectionContainer(extra) { IsoNode(n, Modifier, boundedW, boundedH) }
            } else {
                DisableSelection { IsoNode(n, extra, boundedW, boundedH) }
            }
        }
        return
    }
    // `.ignoresSafeArea()` where the screen pushed the page in: the view
    // extends under the bars there, and nothing inside it does again.
    val safeExtension = LocalSafeExtension.current
    val ignores = j.params.str("safeArea") == "ignore"
    val drop = !safeExtension.isNone && (ignores || !passesSafeExtension(j))
    val bodyExtra = if (drop && ignores) extra.extendedInto(safeExtension) else extra
    if (n.children.isNotEmpty() || j.kind == "hostView") {
        // A container keeps one shape whether or not the screen's extension
        // reaches it: that changes with what the screen shows (a split's
        // column, a stack's top), and a body composed in another place
        // would be composed anew, its state lost (a split's or a stack's),
        // at every such change.
        CompositionLocalProvider(LocalSafeExtension provides (if (drop) SafeExtension.None else safeExtension)) {
            IsoNodeBody(n, bodyExtra, boundedW, boundedH)
        }
    } else {
        // Nothing inside to pass the extension to, or to keep it from: also
        // one shape, or a text field would lose its state when the insets
        // came.
        IsoNodeBody(n, bodyExtra, boundedW, boundedH)
    }
}

/** A node drawn: what `IsoNode` composes once the text selection and the
 *  screen's safe-area extension around it are settled. */
@Composable
private fun IsoNodeBody(n: UNode, extra: Modifier, boundedW: Boolean, boundedH: Boolean) {
    val events = LocalIsoEvents.current
    val j = n.attrs
    var m = baseModifier(n, extra, events, LocalDensity.current.density, LocalOverflowAlignment.current)
    // `.id(_:)` inside a scroll: where a ScrollViewProxy request finds it.
    val vid = j.params.str("vid") ?: ""
    val targets = LocalScrollTargets.current
    if (vid.isNotEmpty() && targets != null) m = m.onGloballyPositioned { targets[vid] = it }
    // A fixed dimension re-bounds the subtree even inside a scroller.
    val bw = boundedW || j.width != null
    val bh = boundedH || j.height != null
    when (j.kind) {
        "stack" -> when (j.axis) {
            "h" -> IsoHStack(n, m, bw, bh)
            "z" -> Box(m, contentAlignment = boxAlign(j)) {
                CompositionLocalProvider(LocalOverflowAlignment provides boxAlign(j)) {
                    for ((i, c) in n.children.withIndex()) key(childKey(c, i)) { IsoNode(c, boxChildModifier(c), bw, bh) }
                }
            }
            else -> if ((j.params.str("grid") ?: "").isNotEmpty()) {
                IsoGrid(n, m, bw, bh)
            } else if (n.children.size == 2 && (j.params.str("inset") ?: "").isNotEmpty()) {
                IsoInsetStack(n, m, bw, bh)
            } else Column(
                m,
                verticalArrangement = Arrangement.spacedBy(j.spacing.orElse(8.0).dp),
                horizontalAlignment = alignH(j),
            ) {
                CompositionLocalProvider(LocalOverflowAlignment provides boxAlign(j)) {
                val safeExtension = LocalSafeExtension.current
                for ((i, c) in n.children.withIndex()) key(childKey(c, i)) {
                    // Only the truly greedy share the leftover (a spacer, a
                    // scroll, an .infinity frame); a row that merely holds a
                    // shape keeps its content height — measured without a
                    // height bound so, past the bottom, it overflows the way
                    // SwiftUI's does instead of being squeezed.
                    val greedy = greedyChild(c, vertical = true) && bh
                    // (A picture that keeps its proportions takes its share or less.)
                    val modifier = if (greedy) Modifier.weight(1f)
                        else if (bh && takesHeight(c)) Modifier.weight(1f, fill = false)
                        else Modifier.wrapContentHeight(align = Alignment.Top, unbounded = true)
                    // The first view touches the top, the last the bottom.
                    val own = if (safeExtension.isNone) SafeExtension.None else SafeExtension(
                        if (i == 0) safeExtension.top else 0.dp,
                        if (i == n.children.lastIndex) safeExtension.bottom else 0.dp)
                    // Provided whether or not there is any: the window's
                    // insets come after the first frame, and a child composed
                    // in another place then would be composed anew (a web
                    // view loaded its page twice at every launch).
                    CompositionLocalProvider(LocalSafeExtension provides own) { IsoNode(c, modifier, bw, bh) }
                }
                }
            }
        }
        "text" -> {
            // An `Image(systemName:)` is a text node carrying its symbol
            // name: drawn from the portable table (Symbols.kt) at the text's
            // size; unknown names keep the guest's fallback glyph.
            val symbol = j.params.str("symbol") ?: ""
            val entry = if (symbol.isNotEmpty()) Symbols.named(symbol) else null
            if (entry != null) {
                val size = (j.size.orElse(17.0) * 1.15).dp
                val m = m.onCapitalsLine(j.size.orElse(17.0))
                val tint = onSelection(colorOf(j, "color") ?: Color.Black)
                val secondary = hexColorOf(j.params.str("symbol2") ?: "")
                if (secondary != null && entry.inner.isNotEmpty()) {
                    // `.foregroundStyle(_:_:)`: the badge in the secondary
                    // style, its glyph in the primary (one tint can't do both).
                    val vector = remember(symbol, entry, tint, secondary) { symbolVector(entry, tint, secondary) }
                    Image(vector, contentDescription = null, modifier = m.size(size))
                } else if (entry.filled && entry.inner.isNotEmpty()) {
                    // A filled badge's glyph is cut out of it (an SF symbol's
                    // `.fill`): drawn in what is behind it, which a tint over
                    // the whole icon would paint over.
                    // (A row drawing its own ground leaves its segment clear:
                    // the ground a grouped row has, then.)
                    val row = LocalRowContainer.current
                    val behind = when {
                        row.isSpecified && row.alpha > 0f -> row
                        row.isSpecified -> groupedRowContainer()
                        else -> MaterialTheme.colorScheme.background
                    }
                    val vector = remember(symbol, entry, tint, behind) { symbolVector(entry, behind, tint) }
                    Image(vector, contentDescription = null, modifier = m.size(size))
                } else {
                    val vector = remember(symbol, entry) { symbolVector(entry) }
                    Icon(vector, contentDescription = null, tint = tint, modifier = m.size(size))
                }
            } else {
                val params = j.params
                val runs = params?.str("runs") ?: ""
                // `.minimumScaleFactor`: Compose 1.7 has no auto-size, so a
                // text that overflows is drawn again smaller, down to it.
                val minScale = params?.str("minScale")?.toFloatOrNull()?.coerceIn(0.01f, 1f)
                var scale by remember(j.vText, minScale) { mutableStateOf(1f) }
                // The width it was last made smaller at: given more (a
                // rotation), it starts again from its full size.
                var shrunkAt by remember(j.vText, minScale) { mutableStateOf(Int.MAX_VALUE) }
                val style = TextStyle(
                    fontSize = (j.size.orElse(17.0) * scale).sp,
                    fontWeight = FontWeight(j.weight.orElse(400)),
                    color = onSelection(colorOf(j, "color") ?: Color.Black),
                    fontFamily = textFontFamily(params, j.weight.orElse(400)),
                    // `.monospacedDigit()`: tabular figures.
                    fontFeatureSettings = if (params?.str("tnum") == "1") "tnum" else null,
                    // `.tracking` / `.kerning`: points between characters (sp,
                    // as the font's size).
                    letterSpacing = params.str("tracking").toFloatOrNull()?.sp ?: TextUnit.Unspecified,
                    // `.multilineTextAlignment`: how a paragraph's lines sit
                    // against each other (where the text sits is its frame's).
                    textAlign = when (params.str("textAlign")) {
                        "leading" -> TextAlign.Start
                        "center" -> TextAlign.Center
                        "trailing" -> TextAlign.End
                        else -> TextAlign.Unspecified
                    },
                )
                val shrink: (TextLayoutResult) -> Unit = { layout ->
                    val width = layout.layoutInput.constraints.maxWidth
                    if (minScale != null && scale < 1f && width > shrunkAt) {
                        scale = 1f
                        shrunkAt = Int.MAX_VALUE
                    } else if (minScale != null && layout.hasVisualOverflow && scale > minScale) {
                        scale = maxOf(minScale, scale * 0.9f)
                        shrunkAt = width
                    }
                }
                val maxLines = j.lines ?: Int.MAX_VALUE
                val truncation = params?.str("truncation") ?: ""
                if (maxLines == 1 && runs.isEmpty() && (truncation == "head" || truncation == "middle")) {
                    EllipsizedLine(j.vText, m, style, truncation)
                } else if (runs.isNotEmpty()) {
                    Text(styledRuns(j.vText, runs, j.size.orElse(17.0)), m, style = style, maxLines = maxLines, overflow = TextOverflow.Ellipsis, onTextLayout = shrink)
                } else {
                    Text(j.vText, m, style = style, maxLines = maxLines, overflow = TextOverflow.Ellipsis, onTextLayout = shrink)
                }
            }
        }
        "spacer" -> Spacer(m.size(j.min.orElse(0.0).dp))
        "divider" -> if (isUpright(j)) VerticalDivider(m.fillMaxHeight()) else HorizontalDivider(m.fillMaxWidth())
        "scroll" -> {
            val horizontal = j.axis == "h"
            if (horizontal) {
                // `.scrollDisabled(true)`: laid out the same, not scrollable.
                val scrollEnabled = j.params.str("scrollDisabled") != "1"
                Row(m.horizontalScroll(rememberScrollState(), enabled = scrollEnabled), verticalAlignment = Alignment.CenterVertically) {
                    CompositionLocalProvider(LocalInScroll provides true, LocalOverflowAlignment provides Alignment.Center) {
                        for ((i, c) in n.children.withIndex()) key(childKey(c, i)) { IsoNode(c, Modifier, boundedW = false, boundedH = bh) }
                    }
                }
            } else {
                IsoVerticalScroll(n, m, bw)
            }
        }
        "image" -> IsoImage(j.src, j.remote, m, pictureScaling(j), tint = j.params.str("template")?.let(::hexColorOf),
            perPoint = j.params.str("perPoint").toFloatOrNull() ?: 1f)
        "textField" -> IsoTextField(
            id = j.id,
            value = j.vText,
            placeholder = j.placeholder,
            editID = j.edit,
            search = false,
            modifier = j.params.str("keys")?.takeIf { it.isNotEmpty() }
                ?.let { keys -> m.onPreviewKeyEvent { keyPress(events, keys, it, j.params.str("keyUp") == "1") } }
                ?: m,
            plain = j.params.str("fieldStyle") == "plain",
            maxLines = j.params.str("maxLines")?.toIntOrNull() ?: 1,
            focusID = j.params.str("focusId") ?: "",
            focusWanted = j.params.str("focus") == "1",
            secure = j.params.str("secure") == "1",
            selectionID = j.params.str("selId") ?: "",
            selectionRequest = j.params.str("sel") ?: "",
            submitID = j.params.str("submit") ?: "",
            editor = j.params.str("editor") == "1",
            keyboardName = j.params.str("keyboard") ?: "",
            // The app's `.font` (a code editor's monospaced one), else
            // the field's own.
            appFont = j.params.takeIf { it.str("appFont") == "1" }?.let { params ->
                FieldFont(j.size.orElse(16.0).toFloat(), textFontFamily(params))
            },
            enabled = j.params.str("disabled") != "1",
        )
        "slider" -> {
            val tint = hexColorOf(j.params.str("tint") ?: "")
            // An edit's beginning and end, only to a guest that asks: another
            // reads "begin" as a value.
            val saysEditing = j.params.str("editing") == "1"
            var editing by remember { mutableStateOf(false) }
            Slider(
                value = j.vNumber(0.0).toFloat(),
                onValueChange = {
                    if (saysEditing && !editing) {
                        editing = true
                        events.send(j.edit, "begin")
                    }
                    events.send(j.edit, it.toString())
                },
                onValueChangeFinished = {
                    if (editing) {
                        editing = false
                        events.send(j.edit, "end")
                    }
                },
                modifier = m.fillMaxWidth(),
                enabled = j.edit.isNotEmpty() && j.params.str("disabled") != "1",
                // Material's stops, where they can be told apart; the app keeps
                // its value to its steps whatever the slider says.
                steps = j.params.str("steps")?.toDoubleOrNull()
                    ?.takeIf { it in 2.0..100.0 && it == Math.rint(it) }?.let { it.toInt() - 1 } ?: 0,
                colors = if (tint == null) SliderDefaults.colors()
                    else SliderDefaults.colors(thumbColor = tint, activeTrackColor = tint),
            )
        }
        "progress" -> if (j.hasV()) {
            // `.tint`: the bar's fill (Material's track and shape otherwise).
            val tint = hexColorOf(j.params.str("tint") ?: "")
            // `.progressViewStyle(.circular)` with a value: a ring filled to it.
            if (j.params.str("pstyle") == "circular") {
                CircularProgressIndicator(
                    progress = { j.vNumber(0.0).toFloat() },
                    modifier = m.size(28.dp),
                    color = tint ?: ProgressIndicatorDefaults.circularColor,
                )
            } else {
                LinearProgressIndicator(
                    progress = { j.vNumber(0.0).toFloat() },
                    modifier = m.fillMaxWidth(),
                    color = tint ?: ProgressIndicatorDefaults.linearColor,
                )
            }
        } else if (j.params.str("pstyle") == "linear") {
            // `.progressViewStyle(.linear)` without a value: an indeterminate bar.
            LinearProgressIndicator(m.fillMaxWidth().graphicsLayer())
        } else {
            // Its own layer: the spinner redraws every frame, and without
            // one each frame re-records everything that shares its layer (a
            // whole transcript around a status row's spinner).
            if ((n.layer?.opacity ?: 1f) <= 0f) {
                // Hidden but holding its place: the same room, no animation
                // (an invisible indicator still ticks every frame).
                Box(m.size(28.dp))
            } else {
                CircularProgressIndicator(m.size(28.dp).graphicsLayer())
            }
        }
        "shape", "gradient" -> {
            // `.trim` on a stroked circle: the arc of a ring.
            val trim = j.params.str("trim") ?: ""
            val strokeColor = colorOf(j, "stroke")
            if (trim.isNotEmpty() && j.shape == "circle" && strokeColor != null) {
                val parts = trim.split(",").mapNotNull { it.toFloatOrNull() }
                val from = parts.getOrElse(0) { 0f }
                val to = parts.getOrElse(1) { 1f }
                val width = j.strokeWidth.orElse(1.0).toFloat()
                Canvas(m) {
                    // Half the stroke each side of the circle, as below.
                    val circle = androidx.compose.ui.geometry.Rect(size.center, size.minDimension / 2)
                    drawArc(
                        color = strokeColor,
                        startAngle = 360f * from,
                        sweepAngle = 360f * (to - from).coerceIn(0f, 1f),
                        useCenter = false,
                        topLeft = circle.topLeft,
                        size = circle.size,
                        style = strokeOf(j.params.str("strokeStyle") ?: "", width.dp.toPx(), density),
                    )
                }
                return
            }
            val custom = j.params.str("path") ?: ""
            // An app's own shape whose path depends on its size: report the
            // actual size at each change. Only the initial unit-square
            // placeholder is hidden. Resize the last fitted outline until
            // the next reply arrives, for both fills and open strokes.
            val pathSizeID = j.params.str("pathSize") ?: ""
            val density = LocalDensity.current.density
            val pathReady = pathSizeID.isEmpty() || !j.params.str("pathFor").isNullOrEmpty()
            var shapeModifier = m
            if (pathSizeID.isNotEmpty()) {
                val lastSent = remember(pathSizeID) { arrayOf("") }
                shapeModifier = shapeModifier.onSizeChanged { size ->
                    if (size.width > 0 && size.height > 0) {
                        val value = pathSizeKey(size.width.toFloat(), size.height.toFloat(), density)
                        if (lastSent[0] != value) {
                            lastSent[0] = value
                            events.send(pathSizeID, value)
                        }
                    }
                }
            }
            val shape = when {
                // An app's own shape: its path in the unit square, scaled to the box.
                custom.isNotEmpty() -> pathShape(custom, pathReady)
                j.shape == "circle" -> InscribedCircle
                j.shape == "capsule" -> RoundedCornerShape(50)
                else -> RoundedCornerShape(j.radius.orElse(0.0).dp)
            }
            // A material fill (`.thinMaterial`, `.glassEffect`): an opaque
            // tonal surface (MaterialChrome.kt).
            val gradient = j.gradient
            val tint = (gradientBrush(j, density) as? androidx.compose.ui.graphics.SolidColor)?.value
            if (gradient.contains("\"material\"") && tint != null) {
                MaterialSurface(shape, tint, modifier = shapeModifier) {
                    for ((i, c) in n.children.withIndex()) key(childKey(c, i)) { IsoNode(c, Modifier, bw, bh) }
                }
                return
            }
            var box = shapeModifier
            colorOf(j, "fill")?.let { box = box.background(it, shape) }
            gradientBrush(j, density)?.let { brush -> box = box.background(brush, shape) }
            // `.stroke`: the outline along the shape's edge, half each side
            // of it as SwiftUI strokes a path, over any fill. (Only a trimmed
            // circle's was drawn, above: `Circle().stroke(…)`, a stroked
            // rounded rectangle and an app's own stroked shape were blank.)
            colorOf(j, "stroke")?.let { color ->
                val width = j.strokeWidth.orElse(1.0).toFloat()
                box = box.drawBehind {
                    val stroke = strokeOf(j.params.str("strokeStyle") ?: "", width.dp.toPx(), density)
                    // An app's own path as it drew it, open or closed.
                    if (custom.isNotEmpty()) {
                        if (pathReady) {
                            drawPath(customPath(custom, size.width, size.height), color, style = stroke)
                        }
                    }
                    else drawOutline(shape.createOutline(size, layoutDirection, this), color, style = stroke)
                }
            }
            Box(box, contentAlignment = Alignment.Center) {
                for ((i, c) in n.children.withIndex()) key(childKey(c, i)) { IsoNode(c, Modifier, bw, bh) }
            }
        }
        "hostView" -> when (j.view) {
            "navstack" -> IsoNavStack(n, m, bw, bh)
            "navsplit" -> IsoNavSplit(n, m, bw, bh)
            "tabs" -> IsoTabs(n, m, bw, bh)
            "menu" -> IsoMenu(n, m)
            // `.datePickerStyle(.graphical)`: the month in it, which the core
            // draws (Material's own needs 360 dp, more than a card has). Its
            // label isn't shown: TalkBack hears it as the group's name.
            "datepicker" -> n.children.firstOrNull()?.let { month ->
                val name = if (j.params.has("a11yLabel")) "" else j.params.str("title")
                Box(m.fillMaxWidth().then(if (name.isNotEmpty()) Modifier.semantics { contentDescription = name } else Modifier),
                    propagateMinConstraints = true) { IsoNode(month, Modifier) }
            } ?: IsoHostView(j, m)
            else -> IsoHostView(j, m)
        }
        "presentation" -> IsoPresentation(n)
        else -> {
            // Semantic list rows carry a `cell` role instead of baked-in
            // chrome — Material row metrics + a hairline separator.
            val params = j.params
            val cell = params.str("cell")
            val place = LocalRowPlace.current
            if (cell == "row" && place != null) {
                // A grouped list's row, as Material 3 draws a list in groups
                // (Android's Settings): rows a little apart in a rounded
                // group, its ends rounded more, on the list's ground; the
                // selected row in the secondary container.
                GroupedRow(n, m, params, place, bw, bh)
            } else if (cell == "header" && place != null) {
                // A group's title, over its rows and in line with their
                // text; a section without one is the space between groups.
                val empty = n.children.all { it.attrs.kind == "box" && it.children.isEmpty() }
                if (empty) Spacer(m.height(16.dp))
                else Box(m.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = if (place.first) 0.dp else 8.dp)) {
                    for ((i, c) in n.children.withIndex()) key(childKey(c, i)) { IsoNode(c, boxChildModifier(c), bw, bh) }
                }
            } else if (cell == "footer" && place != null) {
                // A group's footer: under it, in line with its rows' text.
                Box(m.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 6.dp, bottom = 4.dp)) {
                    for ((i, c) in n.children.withIndex()) key(childKey(c, i)) { IsoNode(c, boxChildModifier(c), bw, bh) }
                }
            } else if (cell == "row" && LocalSidebarList.current) {
                SidebarListRow(n, m, params, bw, bh)
            } else if (cell == "row") {
                // (A row with a view behind it draws its own selection.)
                val selected = params.str("selected") == "1" && params.str("rowOwnBg") != "1"
                val tint = MaterialTheme.colorScheme.primary.copy(alpha = 0.18f)
                val rowModifier = if (selected) m.fillMaxWidth().background(tint) else m.fillMaxWidth()
                // The platform's row metrics, unless the app set its own:
                // `.listRowInsets` on the row ("top,leading,bottom,trailing"),
                // `\.defaultMinListRowHeight` on the list.
                val rowPadding = rowInsetsPadding(params, 11f, 16f)
                // A swipe row slides the whole cell on the list's own ground
                // (a sidebar's grey, the page's): it takes the padding. With
                // Material's surface and inside the padding, its content stood
                // in a lighter box on a sidebar's ground.
                val swipes = n.children.singleOrNull()?.attrs?.params?.str("swipe")?.isNotEmpty() == true
                val ground = pageGround()
                CompositionLocalProvider(
                    LocalRowContainer provides (if (selected) tint.compositeOver(ground) else ground),
                    LocalSwipePadding provides (if (swipes) rowPadding else PaddingValues(0.dp)),
                ) {
                Column(rowModifier) {
                    Box(
                        Modifier.fillMaxWidth()
                            .defaultMinSize(minHeight = LocalListMinRowHeight.current.dp)
                            .then(if (swipes) Modifier else Modifier.padding(rowPadding)),
                        contentAlignment = Alignment.CenterStart,
                    ) {
                        for ((i, c) in n.children.withIndex()) key(childKey(c, i)) { IsoNode(c, boxChildModifier(c), bw, bh) }
                    }
                    // SwiftUI's separators: hidden for the row
                    // (`.listRowSeparator(.hidden)`) or the whole list.
                    if (LocalListSeparators.current && params.str("noSeparator") != "1") {
                        Box(
                            Modifier.fillMaxWidth().height(1.dp)
                                .background(MaterialTheme.colorScheme.outlineVariant))
                    }
                }
                }
            } else if (params.has("swipe") && params.str("swipe").isNotEmpty()) {
                IsoSwipeRow(n, m, bw, bh)
            } else if (params.has("ctxmenu") && params.str("ctxmenu").isNotEmpty()) {
                IsoContextMenuBox(n, m, bw, bh)
            } else {
                // A GeometryReader wrapper: report the size Compose lays out
                // ("<w>x<h>" in dp on the `.geo` id) so the guest rebuilds
                // the reader's content against its CONTAINER, not the canvas.
                // Deduped per composition; a same-size re-report after a
                // remount yields an identical tree (empty patch) and settles.
                var mm = m
                val geo = j.params.str("geo") ?: ""
                if (geo.isNotEmpty()) {
                    val density = LocalDensity.current.density
                    val lastSent = remember(geo) { arrayOf("") }
                    // And where it is in the window ("@<x>,<y>", for
                    // `frame(in: .global)`), outside a scroll only: inside
                    // one it moves with every frame of a scroll, and the
                    // reader would be built again for each.
                    val inScroll = LocalInScroll.current
                    mm = mm.onGloballyPositioned { coordinates ->
                        // A child can size itself to this measurement. Whole dp
                        // can lose pixels on every trip through layout.
                        val w = coordinates.size.width / density.toDouble()
                        val h = coordinates.size.height / density.toDouble()
                        if (w > 0 && h > 0) {
                            val place = if (inScroll) "" else coordinates.positionInWindow().let {
                                "@${(it.x / density).toInt()},${(it.y / density).toInt()}"
                            }
                            val value = "${w}x${h}$place"
                            if (lastSent[0] != value) {
                                lastSent[0] = value
                                events.send(geo, value)
                            }
                        }
                    }
                }
                val fits = j.params.str("fits") ?: ""
                // `.background(view)` / `.overlay(view)` layers ride alongside
                // the content: behind or over it, sized to the box, placed by
                // their own alignment.
                val layered = n.children.any { it.attrs.params.str("layer")?.isNotEmpty() == true }
                if (fits.isNotEmpty()) {
                    IsoFitsBox(n, mm, fits, bw, bh)
                } else if (layered) {
                    val content = n.children.filter { it.attrs.params.str("layer").isNullOrEmpty() }
                    val backgrounds = n.children.filter { it.attrs.params.str("layer") == "background" }
                    val overlays = n.children.filter { it.attrs.params.str("layer") == "overlay" }
                    // `.mask(alignment:_:)`: the box drawn offscreen, then
                    // kept only where the mask's layer draws (DstIn).
                    val masks = n.children.filter { it.attrs.params.str("layer") == "mask" }
                    val composited = if (masks.isEmpty()) mm
                        else mm.graphicsLayer(compositingStrategy = androidx.compose.ui.graphics.CompositingStrategy.Offscreen)
                    Box(composited, contentAlignment = boxAlign(j)) {
                        for (c in backgrounds) IsoLayer(c, bw, bh)
                        CompositionLocalProvider(LocalOverflowAlignment provides boxAlign(j)) {
                            for (c in content) IsoNode(c, boxChildModifier(c), bw, bh)
                        }
                        for (c in overlays) IsoLayer(c, bw, bh)
                        for (c in masks) Box(Modifier.matchParentSize().drawWithContent {
                            val keep = androidx.compose.ui.graphics.Paint().apply { blendMode = androidx.compose.ui.graphics.BlendMode.DstIn }
                            drawIntoCanvas { it.saveLayer(androidx.compose.ui.geometry.Rect(0f, 0f, size.width, size.height), keep) }
                            drawContent()
                            drawIntoCanvas { it.restore() }
                        }) { IsoLayer(c, bw, bh) }
                    }
                } else {
                    Box(mm, contentAlignment = boxAlign(j)) {
                        CompositionLocalProvider(LocalOverflowAlignment provides boxAlign(j)) {
                            for ((i, c) in n.children.withIndex()) key(childKey(c, i)) { IsoNode(c, boxChildModifier(c), bw, bh) }
                        }
                    }
                }
            }
        }
    }
}

/** `ViewThatFits`: the box's children are the candidates; it shows the first
 *  whose ideal size (its max intrinsic width or height) fits the space
 *  offered along the axes given ("h", "v", "hv"), else the last, and is that
 *  view's size, as SwiftUI's is. Intrinsics rather than a measure without
 *  bounds: a horizontal scroll (a carousel, the usual last candidate) can't
 *  be measured unbounded. Only the chosen one is measured and placed. */
@Composable
private fun IsoFitsBox(n: UNode, m: Modifier, axes: String, bw: Boolean, bh: Boolean) {
    val horizontal = 'h' in axes
    val vertical = 'v' in axes
    val alignment = boxAlign(n.attrs)
    Layout(
        modifier = m,
        content = { for ((i, c) in n.children.withIndex()) key(childKey(c, i)) { IsoNode(c, boxChildModifier(c), bw, bh) } },
    ) { measurables, constraints ->
        if (measurables.isEmpty()) return@Layout layout(constraints.minWidth, constraints.minHeight) {}
        var chosen = measurables.lastIndex
        for (i in 0 until measurables.lastIndex) {
            val candidate = measurables[i]
            val fitsWidth = !horizontal || !constraints.hasBoundedWidth ||
                candidate.maxIntrinsicWidth(if (constraints.hasBoundedHeight) constraints.maxHeight else Constraints.Infinity) <= constraints.maxWidth
            val fitsHeight = !vertical || !constraints.hasBoundedHeight ||
                candidate.maxIntrinsicHeight(if (constraints.hasBoundedWidth) constraints.maxWidth else Constraints.Infinity) <= constraints.maxHeight
            if (fitsWidth && fitsHeight) {
                chosen = i
                break
            }
        }
        val placeable = measurables[chosen].measure(constraints.copy(minWidth = 0, minHeight = 0))
        val width = placeable.width.coerceIn(constraints.minWidth, constraints.maxWidth)
        val height = placeable.height.coerceIn(constraints.minHeight, constraints.maxHeight)
        layout(width, height) {
            placeable.place(alignment.align(IntSize(placeable.width, placeable.height), IntSize(width, height), layoutDirection))
        }
    }
}

/** Further down than any line of text. */
private const val NO_LINE = 1_000_000_000

/** A decoration layer inside its box: fills it when greedy (a backdrop, a
 *  stroked border), else sits at its `layerAlign` ("h,v" of start/center/end). */
@Composable
private fun BoxScope.IsoLayer(c: UNode, bw: Boolean, bh: Boolean) {
    val parts = (c.attrs.params.str("layerAlign") ?: "center,center").split(",")
    val h = parts.getOrNull(0) ?: "center"
    val v = parts.getOrNull(1) ?: "center"
    val alignment = when (v) {
        "start" -> when (h) { "start" -> Alignment.TopStart; "end" -> Alignment.TopEnd; else -> Alignment.TopCenter }
        "end" -> when (h) { "start" -> Alignment.BottomStart; "end" -> Alignment.BottomEnd; else -> Alignment.BottomCenter }
        else -> when (h) { "start" -> Alignment.CenterStart; "end" -> Alignment.CenterEnd; else -> Alignment.Center }
    }
    // As SwiftUI's: offered the box's size, never changing it. The layer
    // sits in a box matching its parent's size (a Box keeps one child
    // datum, so `align` and `matchParentSize` cannot share a node), placed
    // there by its alignment; a filling layer measured as an ordinary
    // child would grow to the parent's whole offer and stretch the box.
    val m: Modifier = when {
        c.attrs.growW && c.attrs.growH -> Modifier.fillMaxSize()
        c.attrs.growW -> Modifier.fillMaxWidth()
        c.attrs.growH -> Modifier.fillMaxHeight()
        else -> Modifier
    }
    // A view its alignment guide moved out of the box floats above the
    // screen's bars (param "float"; a menu floated above a composer): the
    // bars are drawn over the content, so it is drawn in a popup, a window
    // of its own above the app's, at the box's place by the layer's
    // alignment (its offset then moves it out). Not focusable, so the field
    // keeps the keyboard, and it takes the taps on it.
    if (c.attrs.params.str("float") == "1") {
        // The popup is a window as large as the view: the view's offset (its
        // guide's) moves the window, not the drawing in it, which the window
        // would clip.
        val density = LocalDensity.current.density
        val moved = IntOffset(
            ((c.layer?.offsetX ?: 0f) * density).roundToInt(),
            ((c.layer?.offsetY ?: 0f) * density).roundToInt())
        // (A floating node's patches always make a new node: FlatTree keeps
        // this copy's scale and opacity right.)
        val unmoved = remember(c) {
            UNode(c.attrs.copy { wireOffsetX = null; wireOffsetY = null }, c.children)
        }
        Box(Modifier.matchParentSize()) {
            Popup(alignment = alignment, offset = moved, properties = PopupProperties(focusable = false, clippingEnabled = false)) {
                IsoNode(unmoved, m, bw, bh)
            }
        }
        return
    }
    // Its words are no line of text of the box's (a badge over a title): a
    // layout has the lines of all in it, the first over the last, and these
    // are never either.
    Layout(
        content = { CompositionLocalProvider(LocalOverflowAlignment provides alignment) { IsoNode(c, m, bw, bh) } },
        modifier = Modifier.matchParentSize(),
    ) { measurables, constraints ->
        val placeables = measurables.map { it.measure(constraints.copy(minWidth = 0, minHeight = 0)) }
        val size = IntSize(constraints.minWidth, constraints.minHeight)
        layout(size.width, size.height, mapOf(FirstBaseline to NO_LINE, LastBaseline to -NO_LINE)) {
            for (p in placeables) p.place(alignment.align(IntSize(p.width, p.height), size, layoutDirection))
        }
    }
}

/** At least [width] by [height] (a node's `rigid`) however little room there
 *  is, which its parent goes on counting it as; the rest lies over the room's
 *  edges as [align] says. */
private data class RigidFrame(val width: Dp, val height: Dp, val align: Alignment) : LayoutModifier {
    override fun MeasureScope.measure(measurable: Measurable, constraints: Constraints): MeasureResult {
        val placeable = measurable.measure(constraints.copy(
            maxWidth = maxOf(constraints.maxWidth, width.roundToPx().coerceAtMost(LONGEST)),
            maxHeight = maxOf(constraints.maxHeight, height.roundToPx().coerceAtMost(LONGEST))))
        val room = IntSize(minOf(placeable.width, constraints.maxWidth), minOf(placeable.height, constraints.maxHeight))
        return layout(room.width, room.height) {
            placeable.place(align.align(IntSize(placeable.width, placeable.height), room, layoutDirection))
        }
    }
    override fun IntrinsicMeasureScope.minIntrinsicWidth(measurable: IntrinsicMeasurable, height: Int) =
        maxOf(measurable.minIntrinsicWidth(height), width.roundToPx())
    override fun IntrinsicMeasureScope.maxIntrinsicWidth(measurable: IntrinsicMeasurable, height: Int) =
        maxOf(measurable.maxIntrinsicWidth(height), width.roundToPx())
    override fun IntrinsicMeasureScope.minIntrinsicHeight(measurable: IntrinsicMeasurable, width: Int) =
        maxOf(measurable.minIntrinsicHeight(width), height.roundToPx())
    override fun IntrinsicMeasureScope.maxIntrinsicHeight(measurable: IntrinsicMeasurable, width: Int) =
        maxOf(measurable.maxIntrinsicHeight(width), height.roundToPx())

    private companion object {
        /** The most Compose's constraints can say of one side beside another as long. */
        const val LONGEST = 32_766
    }
}

/** Greedy children of a Box stretch to fill it (no-ops when unbounded). */
private fun boxChildModifier(c: UNode): Modifier {
    var m: Modifier = Modifier
    val kind = c.attrs.kind
    // A shape, gradient, scroll or spacer fills its box, and so does what
    // holds a GeometryReader (it takes all it is offered); other children
    // fill it only when they ask to (an `.infinity` frame), not because a
    // shape sits somewhere inside them.
    val fills = kind == "shape" || kind == "gradient" || kind == "scroll" || kind == "spacer" || c.holdsReader
    if (c.attrs.expandW || (fills && c.attrs.growW)) m = m.fillMaxWidth()
    if (c.attrs.expandH || (fills && c.attrs.growH)) m = m.fillMaxHeight()
    return m
}

/** How a picture takes the room it is offered, as SwiftUI's does: its own
 *  size whatever that is (not `.resizable()`), all of it (`.resizable()`
 *  alone), the largest box of its proportions inside it (`.scaledToFit()`),
 *  or the smallest that covers it (`.scaledToFill()`). */
private enum class PictureScaling { OWN, STRETCH, FIT, FILL }

private fun pictureScaling(j: NodeAttrs): PictureScaling = when {
    !j.resizable -> PictureScaling.OWN
    !j.fit -> PictureScaling.FILL
    j.params.str("stretch") == "1" -> PictureScaling.STRETCH
    else -> PictureScaling.FIT
}

/** Whether a resizable picture with no height of its own is in a view: its
 *  column offers it what is left, not as much as it likes. */
private fun takesHeight(c: UNode): Boolean {
    val j = c.attrs
    if (j.height != null || j.params.has("maxH") || j.params.has("layer") || j.params.str("fixed").contains("v")) return false
    return when (j.kind) {
        "image" -> j.resizable
        "box", "stack" -> c.children.any(::takesHeight)
        "scroll" -> j.axis == "h" && c.children.any(::takesHeight)
        else -> false
    }
}

/** The size a picture takes: `width` by `height` is its own, infinite
 *  limits are no offer (the shared layout's `pictureSize`). Larger than its
 *  limits, it is centred over them. Neither side is longer than Compose can
 *  lay out (it throws at 2^24 pixels, and its constraints end at 2^18): a very
 *  narrow picture that fills a wide place would be. */
private class PicturePolicy(val width: Float, val height: Float, val scaling: PictureScaling) : MeasurePolicy {
    private fun sized(width: Float, height: Float) = androidx.compose.ui.unit.IntSize(
        width.roundToInt().coerceIn(0, 262_142), height.roundToInt().coerceIn(0, 262_142))
    private fun size(maxWidth: Int, maxHeight: Int): androidx.compose.ui.unit.IntSize {
        val w = maxWidth.takeIf { it != Constraints.Infinity }?.toFloat()
        val h = maxHeight.takeIf { it != Constraints.Infinity }?.toFloat()
        if (scaling == PictureScaling.OWN) return sized(width, height)
        if (scaling == PictureScaling.STRETCH) return sized(w ?: width, h ?: height)
        val across = w?.div(width)
        val down = h?.div(height)
        val scale = if (across != null && down != null) {
            if (scaling == PictureScaling.FIT) minOf(across, down) else maxOf(across, down)
        } else across ?: down ?: 1f
        return sized(width * scale, height * scale)
    }
    override fun MeasureScope.measure(measurables: List<Measurable>, constraints: Constraints): MeasureResult {
        val size = size(constraints.maxWidth, constraints.maxHeight)
        return layout(size.width, size.height) {}
    }
    // (Asked how wide it likes to be, one that stretches has no answer.)
    override fun IntrinsicMeasureScope.maxIntrinsicWidth(measurables: List<IntrinsicMeasurable>, height: Int) =
        if (scaling == PictureScaling.STRETCH) 0 else size(Constraints.Infinity, height).width
    override fun IntrinsicMeasureScope.minIntrinsicWidth(measurables: List<IntrinsicMeasurable>, height: Int) =
        if (scaling == PictureScaling.OWN) width.roundToInt() else 0
    override fun IntrinsicMeasureScope.maxIntrinsicHeight(measurables: List<IntrinsicMeasurable>, width: Int) =
        if (scaling == PictureScaling.STRETCH) 0 else size(width, Constraints.Infinity).height
    override fun IntrinsicMeasureScope.minIntrinsicHeight(measurables: List<IntrinsicMeasurable>, width: Int) =
        if (scaling == PictureScaling.OWN) height.roundToInt() else 0
}

@Composable
private fun IsoImage(source: String, remote: Boolean, m: Modifier, scaling: PictureScaling?, tint: Color? = null,
                     perPoint: Float = 1f) {
    // Read imageTick HERE so this leaf subscribes to it directly: when an async
    // load completes the tick bumps and this composable re-queries the cache
    // even if its parent IsoNode skipped (unchanged node identity).
    @Suppress("UNUSED_VARIABLE") val tick = ComposeTreeState.imageTick.value
    val bitmap = HostServices.imageBitmap(source, remote)
    if (bitmap == null) {
        Spacer(m.size(24.dp))
        return
    }
    if (scaling == null) {
        // An animated or vector picture's still, shrunk to what it is offered.
        Image(bitmap.asImageBitmap(), contentDescription = source, modifier = m, contentScale = ContentScale.Fit)
        return
    }
    // Its own size is its pixels over their scale, in dp.
    val density = LocalDensity.current.density / perPoint
    val policy = remember(bitmap.width, bitmap.height, density, scaling) {
        PicturePolicy(bitmap.width.coerceAtLeast(1) * density, bitmap.height.coerceAtLeast(1) * density, scaling)
    }
    val painter = remember(bitmap) { androidx.compose.ui.graphics.painter.BitmapPainter(bitmap.asImageBitmap()) }
    // `.renderingMode(.template)`: the picture's shape in the colour.
    val colour = remember(tint) { tint?.let { androidx.compose.ui.graphics.ColorFilter.tint(it) } }
    Layout(
        content = {},
        modifier = m
            .semantics { contentDescription = source; role = Role.Image }
            .drawBehind { with(painter) { draw(this@drawBehind.size, colorFilter = colour) } },
        measurePolicy = policy,
    )
}

/**
 * Text input with focus-local state: while focused the field owns the text
 * (Swift re-renders would otherwise reset the caret); when unfocused it
 * follows the serialized value.
 */
@Composable
private fun IsoTextField(
    id: String,
    value: String,
    placeholder: String,
    editID: String,
    search: Boolean,
    modifier: Modifier,
    eventPrefix: String = "",
    plain: Boolean = false,
    maxLines: Int = 1,
    focusID: String = "",
    focusWanted: Boolean = false,
    secure: Boolean = false,
    selectionID: String = "",
    selectionRequest: String = "",
    submitID: String = "",
    editor: Boolean = false,
    keyboardName: String = "",
    appFont: FieldFont? = null,
    enabled: Boolean = true,
) {
    val events = LocalIsoEvents.current
    val fontSize = (appFont?.size ?: 16f).sp
    val fontFamily = appFont?.family
    // A `TextEditor` has as many lines as it is given room for; a TextField
    // has one unless its axis is vertical.
    val multiline = editor || maxLines > 1
    val lines = if (editor) Int.MAX_VALUE else maxLines.coerceAtLeast(1)
    // `.onSubmit`: a field of one line submits with the keyboard's action key
    // (Done, Search in a search field). A field of several lines keeps its
    // Enter for new lines, as iOS's does.
    val submits = submitID.isNotEmpty() && !multiline
    val action = if (!submits) ImeAction.Default else if (search) ImeAction.Search else ImeAction.Done
    // A `SecureField`: masked as it is typed, the password keyboard.
    val masking = if (secure) PasswordVisualTransformation() else VisualTransformation.None
    val keys = KeyboardOptions(keyboardType = softwareKeyboard(keyboardName, secure), imeAction = action)
    // `.focused($state)`: the guest's wish drives focus (and the keyboard);
    // focus changes go back to it.
    val requester = remember(id) { FocusRequester() }
    val focusManager = LocalFocusManager.current
    val keyboard = LocalSoftwareKeyboardController.current
    var hasFocus by remember(id) { mutableStateOf(false) }
    LaunchedEffect(focusID, focusWanted) {
        if (focusID.isEmpty()) return@LaunchedEffect
        if (focusWanted && !hasFocus) {
            requester.requestFocus()
            keyboard?.show()
        } else if (!focusWanted && hasFocus) {
            focusManager.clearFocus()
        }
    }
    val modifier = if (focusID.isEmpty()) modifier else modifier
        .focusRequester(requester)
        .onFocusChanged { state ->
            if (state.isFocused == hasFocus) return@onFocusChanged
            hasFocus = state.isFocused
            if (state.isFocused != focusWanted) events.send(focusID, if (state.isFocused) "1" else "0")
        }
    // TextFieldValue (not a plain String) so the caret survives the
    // recomposition that follows every keystroke's round trip through Swift.
    var local by remember(id) {
        mutableStateOf(
            androidx.compose.ui.text.input.TextFieldValue(
                value, androidx.compose.ui.text.TextRange(value.length)))
    }
    // Reconciliation: texts this field sent that haven't echoed back yet, and
    // the last serialized value reconciled against. A NEW serialized value
    // that matches local (or an in-flight send) is just our own keystroke
    // echoing back — keep the caret. Anything else is a PROGRAMMATIC guest
    // change (a chat composer clearing its draft on send, a formatter) and
    // must win immediately, focused or not — otherwise the stale local text
    // rides back into guest state on the next keystroke.
    val pending = remember(id) { ArrayDeque<String>() }
    var lastSerialized by remember(id) { mutableStateOf(value) }
    if (value != lastSerialized) {
        lastSerialized = value
        if (value == local.text) {
            pending.clear()
        } else {
            val echo = pending.indexOf(value)
            if (echo >= 0) {
                repeat(echo + 1) { pending.removeFirst() }
            } else {
                local = androidx.compose.ui.text.input.TextFieldValue(
                    value, androidx.compose.ui.text.TextRange(value.length))
                pending.clear()
            }
        }
    }
    // `TextField(_:text:selection:)`: the field's selection goes to the guest
    // (selectionID, "start,end" in UTF-16 units, as Compose counts them), and
    // one the app set ("start,end,request") is shown once per request while
    // the field holds the guest's text (typing since wins over it).
    var reportedSelection by remember(id) { mutableStateOf("") }
    var shownRequest by remember(id) { mutableStateOf(0) }
    selectionRequest.split(",").mapNotNull { it.toIntOrNull() }.takeIf { it.size == 3 }?.let { (start, end, request) ->
        if (request > shownRequest) {
            shownRequest = request
            if (value == local.text) {
                val range = androidx.compose.ui.text.TextRange(start.coerceIn(0, value.length), end.coerceIn(0, value.length))
                local = local.copy(selection = range)
                reportedSelection = "${range.min},${range.max}"
            }
        }
    }
    val edited: (androidx.compose.ui.text.input.TextFieldValue) -> Unit = {
        val textChanged = it.text != local.text
        local = it
        if (textChanged) {
            pending.addLast(it.text)
            events.send(editID, eventPrefix + it.text)
        }
        if (selectionID.isNotEmpty()) {
            val selection = "${it.selection.min},${it.selection.max}"
            if (selection != reportedSelection) {
                reportedSelection = selection
                events.send(selectionID, selection)
            }
        }
    }
    val submit = {
        events.send(submitID, "")
        keyboard?.hide()
    }
    val actions = if (submits) KeyboardActions(onAny = { submit() }) else KeyboardActions.Default
    // Return on a hardware keyboard: in a field of one line it submits; in a
    // field of several, Shift-Return is a new line as Return is, as on
    // Apple's platforms and in Android's EditText (Compose's field takes
    // only a bare Enter for one and drops it). An app's own onKeyPress (on
    // the node, outside this) sees the key first.
    val fieldModifier = if (!multiline && !submits) modifier else modifier.onPreviewKeyEvent { event ->
        if (event.type != KeyEventType.KeyDown || (event.key != Key.Enter && event.key != Key.NumPadEnter))
            return@onPreviewKeyEvent false
        if (!multiline) {
            submit()
        } else {
            if (!event.isShiftPressed) return@onPreviewKeyEvent false
            val at = local.selection
            edited(androidx.compose.ui.text.input.TextFieldValue(
                local.text.replaceRange(at.min, at.max, "\n"), androidx.compose.ui.text.TextRange(at.min + 1)))
        }
        true
    }.then(if (editor) Modifier.fillMaxHeight() else Modifier)
    if (plain) {
        // `.textFieldStyle(.plain)`: just the text (the app draws the bubble).
        BasicTextField(
            value = local,
            onValueChange = edited,
            enabled = enabled,
            modifier = fieldModifier.fillMaxWidth(),
            singleLine = !multiline,
            maxLines = lines,
            visualTransformation = masking,
            keyboardOptions = keys,
            keyboardActions = actions,
            // Disabled, greyed as Material's own field is.
            textStyle = TextStyle(fontSize = fontSize, fontFamily = fontFamily,
                color = LocalContentColor.current.let { if (enabled) it else it.copy(alpha = it.alpha * 0.38f) }),
            decorationBox = { inner ->
                Box {
                    if (local.text.isEmpty()) Text(placeholder, fontSize = fontSize, fontFamily = fontFamily, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    inner()
                }
            },
        )
        return
    }
    OutlinedTextField(
        value = local,
        onValueChange = edited,
        enabled = enabled,
        modifier = fieldModifier.fillMaxWidth(),
        placeholder = { Text(placeholder, color = MaterialTheme.colorScheme.onSurfaceVariant) },
        leadingIcon = if (search) {
            { Icon(Icons.Filled.Search, contentDescription = null) }
        } else {
            null
        },
        singleLine = !multiline,
        maxLines = lines,
        visualTransformation = masking,
        keyboardOptions = keys,
        keyboardActions = actions,
        shape = RoundedCornerShape(12.dp),
        textStyle = TextStyle(fontSize = fontSize, fontFamily = fontFamily),
    )
}

/** The keyboard for `.keyboardType` (param "keyboard", UIKit's names). Those
 *  Android has none like get the full one: a keyboard of numbers alone would
 *  leave out letters that iOS's `.numbersAndPunctuation` can type. */
private fun softwareKeyboard(name: String, secure: Boolean): KeyboardType = when (name) {
    "numberPad", "asciiCapableNumberPad" -> if (secure) KeyboardType.NumberPassword else KeyboardType.Number
    "decimalPad" -> if (secure) KeyboardType.NumberPassword else KeyboardType.Decimal
    "phonePad" -> if (secure) KeyboardType.Password else KeyboardType.Phone
    "emailAddress" -> if (secure) KeyboardType.Password else KeyboardType.Email
    "URL" -> if (secure) KeyboardType.Password else KeyboardType.Uri
    "asciiCapable" -> if (secure) KeyboardType.Password else KeyboardType.Ascii
    else -> if (secure) KeyboardType.Password else KeyboardType.Text
}

/** A field's font when the app chose one (param "appFont"): its size, and
 *  its family (`.monospaced`, `.serif`, `Font.custom`), else the system's. */
private class FieldFont(val size: Float, val family: FontFamily?)

/** Semantic tabs: the selected tab's content over the Material bottom
 *  navigation bar (the existing tabbar rendering, fed the same params). */
@Composable
private fun IsoTabs(node: UNode, m: Modifier, bw: Boolean, bh: Boolean) {
    val j = node.attrs
    // `.toolbarVisibility(.hidden, for: .tabBar)` on the tab shown: its
    // content alone, to the bottom edge.
    val barHidden = j.params.str("barHidden") == "1"
    Column(m.fillMaxSize()) {
        Box(Modifier.weight(1f).fillMaxWidth()) {
            // The tab bar below takes the bottom safe area (Material's bar
            // pads for the navigation bar itself).
            val safe = LocalSafeArea.current
            CompositionLocalProvider(LocalSafeArea provides if (barHidden) safe else safe.copy(bottom = 0.dp)) {
                for (c in node.children) IsoNode(c, Modifier.fillMaxSize(), bw, bh)
            }
        }
        if (barHidden) return@Column
        val bar = remember(j) {
            NodeAttrs.of("hostView") { view = "tabbar"; edit = j.edit; v = j.vText; params = j.params }
        }
        IsoHostView(bar, Modifier)
    }
}

/** `Menu`: its label (the app's own view — a symbol, an avatar — or its
 *  words), and its buttons in a dropdown. Option 0 is the label; the
 *  actions are 1… on the wire. */
@Composable
private fun IsoMenu(n: UNode, m: Modifier) {
    val events = LocalIsoEvents.current
    val j = n.attrs
    val edit = j.edit
    val options = j.options ?: emptyList()
    val items = (1 until options.size).map { options[it] }
    var open by remember { mutableStateOf(false) }
    Box(m) {
        val label = n.children.firstOrNull()
        Box(Modifier.clickable { open = true }.padding(6.dp)) {
            if (label != null) {
                IsoNode(label, Modifier)
            } else {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(j.params.str("label") ?: "", color = MaterialTheme.colorScheme.primary)
                    // `.menuIndicator(.hidden)`: the label alone.
                    if (j.params.str("indicator") != "hidden") {
                        Icon(Icons.Filled.ArrowDropDown, contentDescription = null, tint = MaterialTheme.colorScheme.primary)
                    }
                }
            }
        }
        val symbols = j.params.str("symbols").split("\n")
        val roles = j.params.str("roles").split("\n")
        val tints = j.params.str("tints").split("\n")
        val disabled = j.params.str("disabledItems").split("\n")
        val subtitles = j.params.str("subtitles").split("\n")
        val rows = items.mapIndexed { index, title ->
            RowAction(index + 1, title, symbols.getOrNull(index) ?: "", roles.getOrNull(index) == "destructive",
                disabled.getOrNull(index) == "1", tints.getOrNull(index) ?: "", subtitles.getOrNull(index) ?: "")
        }
        IsoDropdown(open, rows, j.params.str("layout"), { open = false }) { events.send(edit, "${it.index}") }
    }
}

/** A menu's rows between two lines, under a heading if they have one (the
 *  guest's `MenuContents`): buttons, by their index among the menu's, on or
 *  off or neither, and menus of their own. */
internal class MenuGroup(var heading: String = "", val rows: MutableList<MenuRow> = mutableListOf())
internal sealed class MenuRow {
    class Item(val index: Int, val on: Boolean?) : MenuRow()
    /** A `ControlGroup`'s buttons and menus side by side: over their titles
     *  (`how` "0"), symbols alone ("1"), or those with as much room at the
     *  ends as between them ("2"). `left` is how many of the next are among
     *  them. */
    class Together(val how: String, var left: Int, val cells: MutableList<MenuRow> = mutableListOf()) : MenuRow()
    class Menu(val title: String, val symbol: String, val groups: List<MenuGroup>) : MenuRow()
}

/** The layout as the guest encodes it; without one, `count` buttons in a
 *  plain list. */
internal fun parseMenuLayout(layout: String, count: Int): List<MenuGroup> {
    if (layout.isEmpty()) return listOf(MenuGroup(rows = MutableList(count) { MenuRow.Item(it, null) }))
    val parts = layout.split("\u001f").map { it.split("\u001e") }
    var at = 0
    fun groups(): List<MenuGroup> {
        val out = mutableListOf(MenuGroup())
        fun add(row: MenuRow) {
            val group = out.last().rows.lastOrNull() as? MenuRow.Together
            if (group != null && group.left > 0) {
                group.left -= 1
                group.cells.add(row)
            } else {
                out.last().rows.add(row)
            }
        }
        while (at < parts.size) {
            val part = parts[at]
            at += 1
            when (part[0]) {
                "i" -> part.getOrNull(1)?.toIntOrNull()?.let { add(MenuRow.Item(it, part.getOrNull(2)?.let { on -> on == "1" })) }
                // Three with their titles, the rest in rows of their own.
                "t" -> part.getOrNull(1)?.toIntOrNull()?.let { all ->
                    val how = part.getOrNull(2) ?: "0"
                    out.last().rows.add(MenuRow.Together(how, if (how == "0") all.coerceAtMost(3) else all))
                }
                "l" -> out.add(MenuGroup())
                "h" -> out.last().heading = part.getOrNull(1) ?: ""
                "m" -> add(MenuRow.Menu(part.getOrNull(1) ?: "", part.getOrNull(2) ?: "", groups()))
                "e" -> return out
            }
        }
        return out
    }
    return groups()
}

/** The drop-down of a menu or a context menu. A menu inside it takes its
 *  place, with a row on top that goes back. */
@Composable
private fun IsoDropdown(open: Boolean, items: List<RowAction>, layout: String, close: () -> Unit, choose: (RowAction) -> Unit) {
    val groups = remember(layout, items.size) { parseMenuLayout(layout, items.size) }
    // The menus gone into since it opened, by their place: their group's,
    // their row's, and theirs among those side by side in it.
    var path by remember(open) { mutableStateOf(emptyList<Triple<Int, Int, Int>>()) }
    DropdownMenu(expanded = open, onDismissRequest = close) {
        var shown = groups
        var title: String? = null
        for ((group, row, cell) in path) {
            val place = shown.getOrNull(group)?.rows?.getOrNull(row)
            val inner = (if (place is MenuRow.Together) place.cells.getOrNull(cell) else place) as? MenuRow.Menu ?: break
            shown = inner.groups
            title = inner.title
        }
        if (title != null) {
            DropdownMenuItem(
                text = { Text(title, fontWeight = FontWeight.SemiBold) },
                leadingIcon = { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = null) },
                onClick = { path = path.dropLast(1) },
            )
            HorizontalDivider()
        }
        shown.forEachIndexed { g, group ->
            if (g > 0) HorizontalDivider()
            if (group.heading.isNotEmpty()) {
                Text(group.heading, Modifier.padding(horizontal = 12.dp, vertical = 8.dp).semantics { heading() },
                    color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.labelMedium)
            }
            group.rows.forEachIndexed { r, row ->
                when (row) {
                    is MenuRow.Item -> items.getOrNull(row.index)?.let { item ->
                        IsoMenuItem(item, row.on) { close(); choose(item) }
                    }
                    is MenuRow.Together -> IsoMenuGroup(row, items, { path = path + Triple(g, r, it) }) { close(); choose(it) }
                    is MenuRow.Menu -> DropdownMenuItem(
                        text = { Text(row.title) },
                        leadingIcon = Symbols.named(row.symbol)?.let { sym -> { Icon(symbolVector(sym), contentDescription = null) } },
                        trailingIcon = { Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null) },
                        onClick = { path = path + Triple(g, r, 0) },
                    )
                }
            }
        }
    }
}

/** A `ControlGroup`'s buttons in a menu, of equal width beside each other:
 *  the symbol over a small title, on a ground of its own while on. */
@Composable
private fun IsoMenuGroup(group: MenuRow.Together, items: List<RowAction>, enter: (Int) -> Unit, choose: (RowAction) -> Unit) {
    val cells = group.cells.withIndex().toList()
    // (SwiftUI's palette scrolls when it has more than six.)
    for (line in cells.chunked(6)) Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp)) {
        if (group.how == "2") Spacer(Modifier.weight(0.5f))
        for ((at, part) in line) {
            val item = when (part) {
                is MenuRow.Item -> items.getOrNull(part.index) ?: continue
                is MenuRow.Menu -> RowAction(0, part.title, part.symbol, false)
                is MenuRow.Together -> continue
            }
            val on = (part as? MenuRow.Item)?.on
            val enabled = !item.disabled
            val symbol = Symbols.named(item.symbol)
            val ink = when {
                !enabled -> MaterialTheme.colorScheme.onSurface.copy(alpha = 0.38f)
                item.destructive -> MaterialTheme.colorScheme.error
                else -> MaterialTheme.colorScheme.onSurface
            }
            Column(
                Modifier.weight(1f).clip(RoundedCornerShape(12.dp))
                    .background(if (on == true) MaterialTheme.colorScheme.secondaryContainer else Color.Transparent)
                    .clickable(enabled = enabled, role = Role.Button) { if (part is MenuRow.Menu) enter(at) else choose(item) }
                    .semantics(mergeDescendants = true) {
                        if (on != null) selected = on
                        if (symbol != null && group.how != "0") contentDescription = item.title
                    }
                    .padding(horizontal = 4.dp, vertical = 12.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                if (symbol != null) Icon(symbolVector(symbol), contentDescription = null, tint = (if (enabled) hexColorOf(item.tint) else null) ?: ink)
                if (symbol == null || group.how == "0") {
                    Text(item.title, color = ink, style = MaterialTheme.typography.labelMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
        }
        if (group.how == "2") Spacer(Modifier.weight(0.5f))
    }
}

/** One row of a menu: its title, its symbol when it has one (in its tint),
 *  red when destructive, dimmed and dead when disabled, a checkmark when it
 *  is a toggle that is on or a picker's choice. */
@Composable
private fun IsoMenuItem(item: RowAction, on: Boolean?, onClick: () -> Unit) {
    val enabled = !item.disabled
    DropdownMenuItem(
        text = {
            Column {
                Text(item.title, color = if (item.destructive && enabled) MaterialTheme.colorScheme.error else Color.Unspecified)
                if (item.subtitle.isNotEmpty()) Text(item.subtitle, style = MaterialTheme.typography.bodySmall)
            }
        },
        leadingIcon = Symbols.named(item.symbol)?.let { sym -> {
            val tint = if (enabled) hexColorOf(item.tint) else null
            if (tint == null) Icon(symbolVector(sym), contentDescription = null) else Icon(symbolVector(sym), contentDescription = null, tint = tint)
        } },
        trailingIcon = if (on == true) { { Icon(Icons.Filled.Check, contentDescription = null) } } else null,
        enabled = enabled,
        modifier = if (on == null) Modifier else Modifier.semantics { selected = on },
        onClick = onClick,
    )
}

/** Semantic navigation, Material idiom: a top app bar when it has content
 *  (back, toolbar items, inline title), a large headline + search field
 *  otherwise, then the screen content. Events ride the node's host-event
 *  channel ("back", "leading:<i>", "trailingItem:<i>", "search:<text>"). */
/** A compact split view's way back to the previous column, for the bar of
 *  the navigation stack at that column's root (null elsewhere). */
private val LocalSplitBack = compositionLocalOf<(() -> Unit)?> { null }

/** The node a `.textSelection` container was just put around (so drawing
 *  it inside the container doesn't wrap it again). */
private val LocalSelectionApplied = compositionLocalOf<UNode?> { null }

/** A `.principal` item's own view, drawn in the bar's centre. */
private val LocalPrincipalView = compositionLocalOf<UNode?> { null }

/** Where a `.fixedSize` view wider or taller than the room its parent gives
 *  is placed: by the parent's alignment (a frame's, a stack's), as SwiftUI
 *  places overflow, not centred. Containers provide it to their children. */
private val LocalOverflowAlignment = compositionLocalOf<Alignment> { Alignment.Center }

/** How far a view's top and bottom are from the screen's edges where the
 *  screen pushed its page in (the status bar's height, a navigation bar's,
 *  the system's navigation bar's): what a view that ignores the safe area
 *  (`.ignoresSafeArea()`, param "safeArea") extends into, as it does on
 *  Apple's platforms. Only views that touch those edges carry it on
 *  ([passesSafeExtension]); a VStack gives its top to its first view and its
 *  bottom to its last. */
private data class SafeExtension(val top: Dp, val bottom: Dp) {
    val isNone: Boolean get() = top <= 0.dp && bottom <= 0.dp
    companion object { val None = SafeExtension(0.dp, 0.dp) }
}
private val LocalSafeExtension = compositionLocalOf { SafeExtension.None }

/** Whether a node's children touch the edges it touches: stacks, plain boxes
 *  (frames, backgrounds, overlays) and the navigation stack (whose page
 *  adds its bar's height), not a padded view, a list's cells or anything
 *  that draws or scrolls its own content. */
private fun passesSafeExtension(j: NodeAttrs): Boolean {
    if (j.padding != null) return false
    val params = j.params
    fun has(key: String) = params.str(key).isNotEmpty()
    return when (j.kind) {
        "stack" -> !has("grid") && !has("inset")
        "box" -> !has("cell") && !has("swipe") && !has("ctxmenu") && !has("fits")
        "hostView" -> j.view == "navstack"
        else -> false
    }
}

/** Drawn reaching `extension` beyond its top and bottom, its place in the
 *  layout unchanged: a view that ignores the safe area. */
private fun Modifier.extendedInto(extension: SafeExtension): Modifier = layout { measurable, constraints ->
    val top = extension.top.roundToPx().coerceAtLeast(0)
    val bottom = extension.bottom.roundToPx().coerceAtLeast(0)
    val inner = if (constraints.hasBoundedHeight) {
        constraints.copy(minHeight = constraints.minHeight + top + bottom, maxHeight = constraints.maxHeight + top + bottom)
    } else {
        constraints
    }
    val placeable = measurable.measure(inner)
    val height = (placeable.height - top - bottom).coerceIn(constraints.minHeight, constraints.maxHeight)
    layout(placeable.width, height) { placeable.place(0, -top) }
}

/** A view that takes the space it is offered and has no size of its own:
 *  none where nothing bounds it (`.fixedSize()`, a scroll's length), as
 *  SwiftUI's has, and none when asked for its intrinsic size (its layout is
 *  a subcomposition, which can't answer: the app stopped there). */
private object TakesWhatItIsOffered : LayoutModifier {
    override fun MeasureScope.measure(measurable: Measurable, constraints: Constraints): MeasureResult {
        val placeable = measurable.measure(constraints.copy(
            maxWidth = if (constraints.hasBoundedWidth) constraints.maxWidth else constraints.minWidth,
            maxHeight = if (constraints.hasBoundedHeight) constraints.maxHeight else constraints.minHeight,
        ))
        return layout(placeable.width, placeable.height) { placeable.place(0, 0) }
    }
    override fun IntrinsicMeasureScope.minIntrinsicWidth(measurable: IntrinsicMeasurable, height: Int) = 0
    override fun IntrinsicMeasureScope.maxIntrinsicWidth(measurable: IntrinsicMeasurable, height: Int) = 0
    override fun IntrinsicMeasureScope.minIntrinsicHeight(measurable: IntrinsicMeasurable, width: Int) = 0
    override fun IntrinsicMeasureScope.maxIntrinsicHeight(measurable: IntrinsicMeasurable, width: Int) = 0
}

/** The navigation stack: its top level in its bar's layout, and the levels
 *  the guest keeps under the top (params "hiddenLevels", "hiddenKeys": its
 *  last children) composed at one place of their own, neither measured nor
 *  placed, so a pop shows a level as it was (its composition, its scroll,
 *  its rows' state) instead of composing it again (NavigationLevels.swift). */
@Composable
private fun IsoNavStack(node: UNode, m: Modifier, bw: Boolean, bh: Boolean) {
    val levels = rememberSaveable(saver = NavLevelStates.Saver) { NavLevelStates(HashMap()) }
    val slots = remember(levels) { NavLevelSlots(levels) }
    val hidden = hiddenNavLevels(node)
    val levelKeys = navLevelKeys(node)
    val levelKey = levelKeys.last()
    val depth = node.attrs.params.str("depth").toIntOrNull() ?: 0
    // A push or a pop is animated as an Android app's are (#547): for 250 ms
    // the level left stays composed in its own screen (its bar, its title,
    // its content, drawn as it was last shown), sliding 30 dp back and
    // fading out, while the level shown slides in from 30 dp the other way
    // and fades in, over it on a push and under it on a pop. The level shown
    // is composed in the frame the move happens in, so the change isn't late.
    val moves = remember { LevelMoves(levelKey, levelKeys, depth) }
    if (moves.shown != levelKey) {
        moves.leaving = moves.shown
        moves.leavingNode = moves.shownNode ?: node
        moves.onward = when {
            moves.shown in levelKeys -> true
            levelKey in moves.shownKeys -> false
            else -> depth >= moves.shownDepth
        }
        moves.shown = levelKey
        moves.shownKeys = levelKeys
        moves.shownDepth = depth
        moves.started++
    }
    moves.shownNode = node
    val progress = remember(moves.started) { Animatable(if (moves.started == 0) 1f else 0f) }
    LaunchedEffect(moves.started) {
        if (moves.started == 0) return@LaunchedEffect
        progress.animateTo(1f, tween(250, easing = FastOutSlowInEasing))
        moves.leaving = null
        moves.leavingNode = null
        moves.settled.intValue++
    }
    moves.settled.intValue
    val leaving = moves.leaving?.takeIf { it != levelKey }
    val leavingNode = moves.leavingNode
    slots.leaving = if (leavingNode != null) leaving else null
    // Each level's saved state (its scroll positions, its fields), kept while
    // a deeper screen shows, so a pop comes back to the root where it was,
    // as on iOS. Keyed by the path to the level (levelKeys, the root's
    // first), not its depth: a screen that replaces another at the same
    // depth starts fresh. The state of every level the path no longer has
    // goes, so a later push there is a new screen: a popped level's once
    // it has finished leaving (its composition saves it as it goes).
    val kept = remember { mutableListOf<String>() }
    LaunchedEffect(node.attrs.params.str("levelKeys"), moves.settled.intValue) {
        val live = levelKeys + listOfNotNull(moves.leaving)
        for (key in kept) if (key !in live) levels.removeState(key)
        kept.clear()
        kept.addAll(live)
    }
    val shift = with(LocalDensity.current) { 30.dp.toPx() } * (if (moves.onward) 1f else -1f)
    val order = when {
        leaving == null || leavingNode == null -> listOf(levelKey)
        moves.onward -> listOf(leaving, levelKey)
        else -> listOf(levelKey, leaving)
    }
    Box(m.then(TakesWhatItIsOffered).fillMaxSize()) {
        for (shownKey in order) key(shownKey) {
            val isLeaving = shownKey == leaving
            Box(
                Modifier
                    .fillMaxSize()
                    .graphicsLayer {
                        val fraction = progress.value
                        if (isLeaving) {
                            translationX = -shift * fraction
                            alpha = 1f - fraction
                        } else if (fraction < 1f) {
                            translationX = shift * (1f - fraction)
                            alpha = (fraction * 2f).coerceAtMost(1f)
                        }
                    }
                    // The level left takes no touches while it goes.
                    .then(if (isLeaving) Modifier.pointerInput(Unit) {
                        awaitPointerEventScope { while (true) awaitPointerEvent().changes.forEach { it.consume() } }
                    } else Modifier)
            ) {
                IsoNavStackShown(
                    if (isLeaving) leavingNode!! else node,
                    Modifier.fillMaxSize(), bw, bh, slots, leaving = isLeaving,
                )
            }
        }
        slots.Hidden(hidden.keys, hidden.nodes, bw, bh)
    }
}

/** A navstack's levels kept hidden under its top: their keys and nodes (the
 *  node's last `hiddenLevels` children), in depth order. */
private class HiddenNavLevels(val keys: List<String>, val nodes: List<UNode>)

private fun hiddenNavLevels(node: UNode): HiddenNavLevels {
    val count = (node.attrs.params.str("hiddenLevels").toIntOrNull() ?: 0).coerceIn(0, node.children.size)
    if (count == 0) return HiddenNavLevels(emptyList(), emptyList())
    val keys = node.attrs.params.str("hiddenKeys").split('\u001E')
    return HiddenNavLevels(keys.take(count), node.children.takeLast(count))
}

/** The keys of a navstack's levels, its root's first and its top's last
 *  (param "levelKeys"; by depth when the guest gives none). */
private fun navLevelKeys(node: UNode): List<String> {
    val keys = node.attrs.params.str("levelKeys")
    if (keys.isNotEmpty()) return keys.split('\u001E')
    return listOf("level" + (node.attrs.params.str("depth").toIntOrNull() ?: 0))
}

/** A navstack's moves between levels: the level shown (its path, its depth,
 *  its node as this composition has it), the one a move left (null: none)
 *  as it was last shown, which way it went (a push onward, a pop back), and
 *  how many moves there have been (each one's transition is keyed by it). */
private class LevelMoves(var shown: String, var shownKeys: List<String>, var shownDepth: Int) {
    var shownNode: UNode? = null
    var leaving: String? = null
    var leavingNode: UNode? = null
    var onward = true
    var started = 0
    val settled = androidx.compose.runtime.mutableIntStateOf(0)
}

/** A navstack's children but its hidden levels: its top's content, then a
 *  `.principal` item's view when it has one. */
private fun shownNavChildren(node: UNode): List<UNode> {
    val count = (node.attrs.params.str("hiddenLevels").toIntOrNull() ?: 0).coerceIn(0, node.children.size)
    return if (count == 0) node.children else node.children.dropLast(count)
}

/** What a level's content reads of the stack around it, as the top slot
 *  gives it: given again while the level is hidden, so moving it between the
 *  top and the hidden place changes nothing its views read. */
private data class NavLevelLocals(
    val safeExtension: SafeExtension,
    val splitBack: (() -> Unit)?,
    val safeArea: EdgeInsets,
    val chrome: EdgeInsets,
    val edgeScroll: UNode?,
    val barScroll: BarScroll?,
)

/** Each level's saved state (`rememberSaveable`: its scroll positions, its
 *  fields), by its key: a registry of its own while it is composed, and what
 *  it held when its composition went (a level popped past what the guest
 *  keeps), restored when it is composed again. Compose's SaveableStateHolder
 *  did this until a level moved between compositions (the top slot of a
 *  pinned bar is a subcomposition, the hidden place is not), which it takes
 *  for the key used twice. */
private class NavLevelStates(val saved: HashMap<String, Map<String, List<Any?>>>) {
    private val registries = HashMap<String, SaveableStateRegistry>()

    fun registry(key: String, parent: SaveableStateRegistry?): SaveableStateRegistry =
        registries.getOrPut(key) { SaveableStateRegistry(saved.remove(key)) { parent?.canBeSaved(it) ?: true } }

    /** Its values as they are (before its views let go of them). */
    fun save(key: String) {
        registries[key]?.let { saved[key] = it.performSave() }
    }

    /** Its composition is gone: composed again, it restores what was saved. */
    fun forget(key: String) {
        registries.remove(key)
    }

    /** Off the path: nothing of it is kept. */
    fun removeState(key: String) {
        saved.remove(key)
        registries.remove(key)
    }

    companion object {
        val Saver = Saver<NavLevelStates, HashMap<String, Map<String, List<Any?>>>>(
            save = { states ->
                for (key in states.registries.keys) states.save(key)
                HashMap(states.saved)
            },
            restore = { NavLevelStates(it) },
        )
    }
}

/** Each level of a stack as movable content, by its key: composed in the
 *  top's slot while it is the top and at the stack's hidden place while it
 *  is kept under it, the same composition either way. */
private class NavLevelSlots(val levels: NavLevelStates) {
    private val contents = HashMap<String, @Composable (List<UNode>, Boolean, Boolean, Boolean) -> Unit>()
    private val locals = HashMap<String, NavLevelLocals>()
    private var top: String? = null

    private fun content(key: String) = contents.getOrPut(key) {
        movableContentOf { nodes: List<UNode>, hidden: Boolean, bw: Boolean, bh: Boolean ->
            // The top's are those of where it stands; a hidden level's,
            // those it had as the top (its saved state's registry, the same
            // object wherever it is).
            val here = NavLevelLocals(
                LocalSafeExtension.current, LocalSplitBack.current, LocalSafeArea.current,
                LocalChrome.current, LocalEdgeScroll.current, LocalBarScroll.current,
            )
            val given = if (hidden) locals[key] ?: here else here
            if (!hidden) locals[key] = here
            val registry = levels.registry(key, LocalSaveableStateRegistry.current)
            CompositionLocalProvider(
                LocalSaveableStateRegistry provides registry,
                LocalSafeExtension provides given.safeExtension,
                LocalSplitBack provides given.splitBack,
                LocalSafeArea provides given.safeArea,
                LocalChrome provides given.chrome,
                LocalEdgeScroll provides given.edgeScroll,
                LocalBarScroll provides given.barScroll,
            ) {
                NavLevelLayout(hidden) {
                    for (c in nodes) IsoNode(c, Modifier.fillMaxSize(), bw, bh)
                }
            }
            // Remembered after its views, so let go of before them: their
            // values are saved while they still give them (a move between
            // compositions lets go of it and takes it again, harmlessly).
            DisposableEffect(Unit) { onDispose { levels.save(key) } }
        }
    }

    /** The level a push or a pop is leaving, while it goes: composed where
     *  the transition draws it, not at the hidden place. */
    var leaving: String? = null

    /** The top level, where the stack's layout puts it (or the level a move
     *  is leaving, in its own screen's layout as it goes). */
    @Composable
    fun Top(key: String, nodes: List<UNode>, bw: Boolean, bh: Boolean, leaving: Boolean = false) {
        if (!leaving) top = key
        content(key)(nodes, false, bw, bh)
    }

    /** The levels kept under the top: composed, not measured or placed. */
    @Composable
    fun Hidden(keys: List<String>, nodes: List<UNode>, bw: Boolean, bh: Boolean) {
        val going = leaving
        Layout({
            for ((i, levelKey) in keys.withIndex()) {
                if (i < nodes.size && levelKey != going) key(levelKey) { content(levelKey)(listOf(nodes[i]), true, bw, bh) }
            }
        }, Modifier) { _, _ -> layout(0, 0) {} }
        val live = keys.toSet() + listOfNotNull(top, going)
        SideEffect {
            for (gone in contents.keys - live) levels.forget(gone)
            contents.keys.retainAll(live)
            locals.keys.retainAll(live)
        }
    }
}

/** A level's place: the top's fills it; a hidden level's is neither
 *  measured nor placed (its composition stays). */
@Composable
private fun NavLevelLayout(hidden: Boolean, content: @Composable () -> Unit) {
    Layout(content, if (hidden) Modifier else Modifier.fillMaxSize()) { measurables, constraints ->
        if (hidden) {
            layout(0, 0) {}
        } else {
            val placeables = measurables.map { it.measure(constraints) }
            layout(constraints.maxWidth, constraints.maxHeight) { placeables.forEach { it.place(0, 0) } }
        }
    }
}

@Composable
private fun IsoNavStackShown(
    node: UNode, m: Modifier, bw: Boolean, bh: Boolean,
    slots: NavLevelSlots, leaving: Boolean = false,
) {
    val j = node.attrs
    val p = j.params
    val edit = j.edit
    val depth = p.str("depth").toIntOrNull() ?: 0
    val inline = p.str("displayMode") == "inline"
    val title = p.str("title")
    val splitBack = if (depth == 0) LocalSplitBack.current else null
    val levelKey = navLevelKeys(node).last()
    // The content, then a `.principal` item's own view when it has one (the
    // levels kept hidden after them are the stack's hidden place's).
    val shown = shownNavChildren(node)
    val principalView = if (p.str("principalContent") == "1" && shown.size > 1) shown.last() else null
    val content = if (principalView != null) shown.dropLast(1) else shown
    // `.toolbarVisibility(_:for: .navigationBar)`: hidden takes the bar and
    // the title away; visible shows the bar where it would have none.
    val barVisibility = p.str("barVisibility")
    val showBar = when (barVisibility) {
        "hidden" -> false
        "visible" -> true
        else -> depth > 0 || p.str("leading").isNotEmpty() ||
            p.str("trailingItems").isNotEmpty() || inline || splitBack != null || principalView != null
    }
    val bar: (@Composable () -> Unit)? = if (!showBar) null else ({
        // The stack's params pass through to its bar (the items, their
        // symbols, labels, fonts and menus, the principal), so none is lost
        // on the way as an icon font's and the menus once were. The bar's
        // own keys that only other chrome sets go; the title and the back
        // are the stack's to say.
        val back = p.str("backHidden") != "1" && (depth > 0 || splitBack != null)
        val bar = remember(p, edit, inline, title, back) {
            val barParams = p.with(
                put = mapOf(
                    "title" to (if (inline) title else ""),
                    // `.navigationBarBackButtonHidden` takes the Back away (the
                    // system's back still pops, as Android's always does).
                    "back" to (if (back) "1" else "0"),
                ),
                remove = listOf("large", "inlineAlpha", "prompt", "trailing"),
            )
            NodeAttrs.of("hostView") { view = "navbar"; this.edit = edit; params = barParams }
        }
        CompositionLocalProvider(LocalPrincipalView provides principalView, LocalSplitBack provides splitBack) {
            IsoHostView(bar, Modifier)
        }
    })
    val safe = LocalSafeArea.current
    // How far this stack is from the screen's edges where they were padded
    // (it takes the top itself, so that's its bottom).
    val outerExtension = LocalSafeExtension.current
    // Bar-only chrome (no large title, no search field) pins over the
    // content, as on iOS: the content runs up under it to the top of the
    // screen, and the screen's scroll takes the bar's height as its inset.
    val pinned = bar != null && (inline || title.isEmpty()) && p.str("searchPrompt").isEmpty()
    // What stands over the content and isn't pinned: the bar in a row of its
    // own, the large title, the search field.
    val header: @Composable () -> Unit = {
        Column(Modifier.fillMaxWidth()) {
            // Below the status bar: the rows here sit on the page, not over it.
            Spacer(Modifier.height(safe.top))
            bar?.invoke()
            if (!inline && title.isNotEmpty() && barVisibility != "hidden") {
                // A top-level screen's title as Material's large top app bar
                // sets it: the headline type, regular weight, room above it.
                Text(
                    title,
                    Modifier.padding(start = 16.dp, end = 16.dp, top = if (bar == null) 28.dp else 8.dp, bottom = 12.dp),
                    style = MaterialTheme.typography.headlineMedium,
                    color = MaterialTheme.colorScheme.onSurface,
                )
            }
            if (p.str("searchPrompt").isNotEmpty()) {
                IsoTextField(
                    id = "$edit#search",
                    value = p.str("searchValue"),
                    placeholder = p.str("searchPrompt"),
                    editID = edit,
                    search = true,
                    modifier = Modifier.padding(horizontal = 16.dp).padding(bottom = 8.dp),
                    eventPrefix = "search:",
                )
            }
        }
    }
    // A pinned bar needs a subcomposition (below), which costs a frame when a
    // pop brings its level back; a column does for the rest. A level whose bar
    // comes or goes changes layout a frame after its views did: its content
    // moves to the other's composition then, and moved in the update that
    // gives it new views, Compose lost those and the old ones stayed on the
    // screen (a split's detail whose empty root has no bar and whose first
    // selection has one).
    var subcomposed by remember { mutableStateOf(pinned) }
    SideEffect { if (subcomposed != pinned) subcomposed = pinned }
    if (!subcomposed) {
        Column(m.fillMaxSize()) {
            header()
            Box(Modifier.weight(1f).fillMaxWidth()) {
                CompositionLocalProvider(LocalSplitBack provides null, LocalSafeArea provides safe.copy(top = 0.dp)) {
                    slots.Top(levelKey, content, bw, bh, leaving)
                }
            }
        }
        return
    }
    val target = if (pinned) edgeScroll(content.singleOrNull()) else null
    val chrome = LocalChrome.current
    val edgeScrollAround = LocalEdgeScroll.current
    val barScrollAround = LocalBarScroll.current
    val density = LocalDensity.current
    // The page's ground (the content's own backdrop, a Form's grouped
    // fill, when it paints one): what the scroll edge washes toward.
    val ground = backdropColor(content.singleOrNull()) ?: pageGround()
    // `.scrollEdgeEffectStyle(.hard, for: .top)` on the scroll: a band.
    val hardEdge = target?.attrs?.params?.str("edgeTop") == "hard"
    // Only a scroll passes under the bar (other content sits below it):
    // the bar is then on an opaque band, in Material's scrolled colour
    // while the scroll has content under it (the scroll says: BarScroll).
    val underBar = target != null
    // `.toolbarBackground(.hidden, for: .navigationBar)`: no band, so
    // what is behind the stack (a full-screen background) shows through.
    val barBackgroundHidden = p.str("barBackground") == "hidden"
    val barScroll = remember { BarScroll() }
    // It lays out a level without a pinned bar too, for the frame before the
    // column takes it.
    //
    // What stands over the content is measured first and the content composed
    // with its height in the same pass (as in IsoInsetStack): its inset is
    // right in the first frame.
    SubcomposeLayout(m.fillMaxSize()) { constraints ->
        val barPlaceables = subcompose("bar") {
            if (pinned) {
                Box(Modifier.fillMaxWidth().padding(top = safe.top)) {
                    bar!!()
                }
            } else {
                header()
            }
        }.map { it.measure(constraints.copy(minWidth = 0, minHeight = 0)) }
        val barBottom = barPlaceables.maxOfOrNull { it.height } ?: 0
        val barHeight = with(density) { barBottom.toDp() }
        val inner = EdgeInsets(barHeight, chrome.bottom)
        // Pinned, the content has the whole height, from under the bar; else
        // what is left below what stands over it.
        val mainTop = if (pinned) 0 else barBottom
        val mainConstraints = if (pinned || !constraints.hasBoundedHeight) constraints else {
            val left = (constraints.maxHeight - mainTop).coerceAtLeast(0)
            constraints.copy(minHeight = left, maxHeight = left)
        }
        val mainPlaceables = subcompose("main") {
            CompositionLocalProvider(
                // A page below the bar (not a scroll under it): a view in
                // it that ignores the safe area reaches up under the bar
                // and the status bar (the bar's height counts both).
                LocalSafeExtension provides (when {
                    !pinned -> outerExtension
                    underBar -> SafeExtension.None
                    else -> SafeExtension(inner.top + outerExtension.top, inner.bottom + outerExtension.bottom)
                }),
                LocalSplitBack provides null,
                LocalSafeArea provides safe.copy(top = 0.dp),
                LocalChrome provides (if (!pinned) chrome else if (underBar) inner else EdgeInsets()),
                LocalEdgeScroll provides (if (pinned) target else edgeScrollAround),
                LocalBarScroll provides (if (!pinned) barScrollAround else if (underBar) barScroll else null),
            ) {
                Box(Modifier.fillMaxSize()
                    .then(if (pinned && !underBar) Modifier.padding(top = inner.top, bottom = inner.bottom) else Modifier)) {
                    slots.Top(levelKey, content, bw, bh, leaving)
                }
            }
        }.map { it.measure(mainConstraints) }
        val width = maxOf(constraints.minWidth, mainPlaceables.maxOfOrNull { it.width } ?: 0)
        val height = maxOf(constraints.minHeight, mainTop + (mainPlaceables.maxOfOrNull { it.height } ?: 0))
        // What the bar sits on, from the top of the screen (the status
        // bar's area with it) to the bar's bottom; hard: and its line
        // below.
        val edgePlaceables = subcompose("edge") {
            if (underBar && !barBackgroundHidden) BarBand(ground, barScroll.under, hardEdge)
        }.map { it.measure(Constraints.fixed(width, barBottom + if (hardEdge) with(density) { HardEdgeLine.roundToPx().coerceAtLeast(1) } else 0)) }
        layout(width, height) {
            // A pinned bar is drawn over the content; other content over
            // what stands above it, as in a column.
            if (!pinned) barPlaceables.forEach { it.place(0, 0) }
            mainPlaceables.forEach { it.place(0, mainTop) }
            edgePlaceables.forEach { it.place(0, 0) }
            if (pinned) barPlaceables.forEach { it.place(0, 0) }
        }
    }
}

/** A compact split's moves between columns: the column shown, the one a
 *  move left (-1: none), which way it went, and how many moves there have
 *  been (each one's transition is keyed by it). */
private class PaneMoves(var shown: Int) {
    var leaving = -1
    /** The column the move left, as it was last shown. */
    var leavingNode: UNode? = null
    /** The column shown, as this composition has it. */
    var shownNode: UNode? = null
    var onward = true
    var started = 0
    val settled = androidx.compose.runtime.mutableIntStateOf(0)
}

/** How many screens a pane's navigation stack has pushed (0 for a pane
 *  that is not a stack), looking through the boxes modifiers make. */
private fun stackDepth(pane: UNode?): Int {
    var current = pane
    while (current != null) {
        if (current.attrs.view == "navstack") {
            return current.attrs.params.str("depth")?.toIntOrNull() ?: 0
        }
        current = if (current.children.size == 1) current.children[0] else null
    }
    return 0
}

/** Each column's root as movable content: a window that gets narrow or wide
 *  moves the ones it still shows from one layout to the other, the same
 *  composition (a web page in the detail isn't loaded again). A root that
 *  isn't greedy stands in the column's middle, as SwiftUI places it. */
private class SplitRoots {
    private val roots = HashMap<Int, @Composable (UNode, Boolean, Boolean) -> Unit>()

    fun root(column: Int) = roots.getOrPut(column) {
        movableContentOf { node: UNode, bw: Boolean, bh: Boolean ->
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                IsoNode(node, if (node.attrs.expandH || node.attrs.kind == "hostView") Modifier.fillMaxSize() else Modifier, bw, bh)
            }
        }
    }
}

/** Semantic split view: sidebar | content | detail columns with hairline
 *  dividers on a wide canvas (240/340dp columns like the shared examples
 *  were designed against); a COMPACT canvas collapses to a single-pane
 *  drill — a tap in the visible pane advances (the row's own click fired
 *  first), the back row retreats — matching SwiftUI's compact split view. */
@Composable
private fun IsoNavSplit(node: UNode, m: Modifier, bw: Boolean, bh: Boolean) {
    val events = LocalIsoEvents.current
    val roots = remember { SplitRoots() }
    BoxWithConstraints(m.fillMaxSize()) {
        if (maxWidth < 700.dp) {
            // The compact split: one column at a time. The guest decides
            // when to move on (a List selection advances; a cleared one goes
            // back: `compact` + `compactTick`), and every move is reported
            // ("compact:<column>", ":back" when it went back, which clears
            // the selections past it, as SwiftUI's compact split does).
            val params = node.attrs.params
            val edit = node.attrs.edit
            val names = if (node.children.size == 2) listOf("sidebar", "detail") else listOf("sidebar", "content", "detail")
            val tick = params?.str("compactTick") ?: ""
            val target = names.indexOf(params?.str("compact") ?: "")
            // Starts where the guest wants it: a selection made before the
            // split first composed (restored, or set at launch) arrives as
            // the tick already seen, so only this shows it.
            var pane by remember { mutableStateOf(target.coerceIn(0, node.children.size - 1)) }
            val seenTick = remember { arrayOf(tick) }
            fun go(next: Int) {
                if (next == pane || next < 0 || next >= node.children.size) return
                if (edit.isNotEmpty()) events.send(edit, "compact:" + names[next] + (if (next < pane) ":back" else ""))
                pane = next
            }
            LaunchedEffect(tick) {
                if (tick != seenTick[0]) {
                    seenTick[0] = tick
                    if (target >= 0) pane = target
                }
            }
            // System back from a pushed pane returns to the one before it,
            // as the pane's own back does, instead of leaving the app; but a
            // pane whose stack has screens pushed (a build opened from an
            // app's builds) goes back through them first, as SwiftUI's
            // collapsed split does: this handler steps aside for the
            // runtime's back, which pops the innermost stack.
            BackHandler(enabled = pane > 0 && stackDepth(node.children.getOrNull(pane)) == 0) { go(pane - 1) }
            // One column of the split, as it's shown: its own back row
            // when it isn't a stack (whose bar shows the way back), on its
            // content's ground (a grouped list's container tone, under its
            // title too; the page's otherwise).
            @Composable
            fun SplitColumn(index: Int, shown: UNode? = null) {
                val child = shown ?: node.children.getOrNull(index) ?: return
                val paneIsStack = child.attrs.view == "navstack"
                Column(Modifier.fillMaxSize()) {
                    if (index > 0 && !paneIsStack) {
                        Text(
                            "\u2039 Back",
                            Modifier
                                .clickable { go(index - 1) }
                                .padding(horizontal = 14.dp, vertical = 10.dp),
                            color = MaterialTheme.colorScheme.primary,
                            fontSize = 16.sp,
                        )
                    }
                    val ground = paneGround(child)
                    Box(
                        Modifier
                            .weight(1f)
                            .fillMaxWidth()
                            .background(ground)
                    ) {
                        // The pane's own bar shows the way back.
                        CompositionLocalProvider(
                            LocalSplitBack provides (if (index > 0) ({ go(index - 1) }) else null),
                            LocalGround provides ground,
                        ) { roots.root(index)(child, bw, bh) }
                    }
                }
            }
            // A move between columns is a push (onward) or a pop (back),
            // animated as an Android app's are (#547): for 250 ms the column
            // left stays composed (its state and scroll kept), sliding 30 dp
            // back and fading out, while the column shown slides in from
            // 30 dp the other way and fades in, over it going onward and
            // under it going back. The column shown is composed and laid out
            // in the frame the move happens in, so the change isn't late.
            val moves = remember { PaneMoves(pane) }
            if (moves.shown != pane) {
                moves.leaving = moves.shown
                // As it was last shown: the move may change what it holds
                // (a selection cleared going back), as SwiftUI's split keeps
                // the column it leaves as it was while it goes.
                moves.leavingNode = moves.shownNode ?: node.children.getOrNull(moves.shown)
                moves.onward = pane > moves.shown
                moves.shown = pane
                moves.started++
            }
            moves.shownNode = node.children.getOrNull(pane)
            val progress = remember(moves.started) { Animatable(if (moves.started == 0) 1f else 0f) }
            LaunchedEffect(moves.started) {
                if (moves.started == 0) return@LaunchedEffect
                progress.animateTo(1f, tween(250, easing = FastOutSlowInEasing))
                moves.leaving = -1
                moves.leavingNode = null
                moves.settled.intValue++
            }
            moves.settled.intValue
            val leaving = moves.leaving.takeIf { it >= 0 && it != pane }
            val shift = with(LocalDensity.current) { 30.dp.toPx() } * (if (moves.onward) 1f else -1f)
            val order = when {
                leaving == null -> listOf(pane)
                moves.onward -> listOf(leaving, pane)
                else -> listOf(pane, leaving)
            }
            Box(Modifier.fillMaxSize()) {
                for (index in order) key(index) {
                    val isLeaving = index == leaving
                    Box(
                        Modifier
                            .fillMaxSize()
                            .graphicsLayer {
                                val fraction = progress.value
                                if (isLeaving) {
                                    translationX = -shift * fraction
                                    alpha = 1f - fraction
                                } else if (fraction < 1f) {
                                    translationX = shift * (1f - fraction)
                                    alpha = (fraction * 2f).coerceAtMost(1f)
                                }
                            }
                            // The column left takes no touches while it goes.
                            .then(if (isLeaving) Modifier.pointerInput(Unit) {
                                awaitPointerEventScope { while (true) awaitPointerEvent().changes.forEach { it.consume() } }
                            } else Modifier)
                    ) {
                        SplitColumn(index, if (isLeaving) moves.leavingNode else null)
                    }
                }
            }
        } else {
            Row(Modifier.fillMaxSize()) {
                val divider: @Composable () -> Unit = {
                    Box(
                        Modifier.width(1.dp).fillMaxHeight()
                            .background(MaterialTheme.colorScheme.outlineVariant))
                }
                val p = node.attrs.params
                val sidebarWidth = (p?.str("sidebarWidth")?.toIntOrNull() ?: 240).dp
                val contentWidth = (p?.str("contentWidth")?.toIntOrNull() ?: 340).dp
                // The sidebar on Material's container tone, as a navigation
                // pane is.
                Box(
                    Modifier.width(sidebarWidth).fillMaxHeight()
                        .background(groupedGround())) {
                    node.children.getOrNull(0)?.let {
                        CompositionLocalProvider(LocalGround provides groupedGround()) { roots.root(0)(it, bw, bh) }
                    }
                }
                divider()
                if (node.children.size == 2) {
                    // Two-column split (sidebar + detail): the detail takes the rest.
                    Box(Modifier.weight(1f).fillMaxHeight()) {
                        node.children.getOrNull(1)?.let { roots.root(1)(it, bw, bh) }
                    }
                } else {
                    Box(Modifier.width(contentWidth).fillMaxHeight()) {
                        node.children.getOrNull(1)?.let { roots.root(1)(it, bw, bh) }
                    }
                    divider()
                    Box(Modifier.weight(1f).fillMaxHeight()) {
                        node.children.getOrNull(2)?.let { roots.root(2)(it, bw, bh) }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun IsoHostView(n: NodeAttrs, m: Modifier) {
    val events = LocalIsoEvents.current
    // Tabbar icons load through the async bitmap cache; subscribe to imageTick so
    // they refresh on load even when the enclosing IsoNode skipped.
    @Suppress("UNUSED_VARIABLE") val tick = ComposeTreeState.imageTick.value
    val p = n.params
    val edit = n.edit
    when (val view = n.view) {
        "navbar" -> {
            val barTitle: @Composable () -> Unit = {
                // Large-title mode: the inline bar title fades in only as the
                // big in-content title collapses under the bar.
                val alpha = if (p.str("large") == "1") {
                    p.str("inlineAlpha").toFloatOrNull() ?: 1f
                } else {
                    1f
                }
                val principalView = LocalPrincipalView.current
                val principalIndex = p.str("principal").toIntOrNull() ?: -1
                val trailingTitles = p.str("trailingItems").split("\n")
                if (principalView != null) {
                    // Measured at its own size: a view taller than the bar (an
                    // avatar with a name pill hanging below) overflows it. Its
                    // own width too, not the slot's: the centre-aligned bar
                    // then centres it on the screen, as iOS does, rather than
                    // in the room the back button leaves.
                    Box(Modifier.wrapContentHeight(unbounded = true), contentAlignment = Alignment.Center) {
                        IsoNode(principalView, Modifier.wrapContentHeight(unbounded = true))
                    }
                } else if (principalIndex >= 0 && principalIndex < trailingTitles.size) {
                    // A worded principal item: a title-styled button.
                    TextButton(onClick = { events.send(edit, "trailingItem:$principalIndex") }) {
                        Text(trailingTitles[principalIndex], color = LocalContentColor.current, fontWeight = FontWeight.SemiBold)
                    }
                } else {
                    Text(
                        p.str("title"),
                        Modifier.alpha(alpha),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
            val barNavigation: @Composable () -> Unit = {
                Row(Modifier.padding(start = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    val splitBack = LocalSplitBack.current
                    if (p.str("back") == "1") {
                        BarButton(onClick = { if (splitBack != null) splitBack() else events.send(edit, "back") }, icon = true) {
                            Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back")
                        }
                    }
                    // Leading toolbar items (ToolbarItem(placement: .navigation)):
                    // newline-joined titles, evented as "leading:<i>".
                    val leading = p.str("leading")
                    if (leading.isNotEmpty()) {
                        val symbols = p.str("leadingSymbols").split("\n")
                        val labels = p.str("leadingLabels").split("\n")
                        val disabled = p.str("leadingDisabled").split("\n")
                        val menus = barMenus(p, "leading")
                        val fonts = p.str("leadingFonts").split("\n")
                        val styles = barItemStyles(p, "leading")
                        leading.split("\n").forEachIndexed { i, title ->
                            IsoBarItem(title, symbols.getOrNull(i) ?: "", labels.getOrNull(i) ?: "", disabled = disabled.getOrNull(i) == "1",
                                menu = menus.getOrNull(i), onMenu = { j -> events.send(edit, "leadingMenu:$i:$j") },
                                font = fonts.getOrNull(i) ?: "", style = styles.getOrNull(i)) { events.send(edit, "leading:$i") }
                        }
                    }
                }
            }
            val barActions: @Composable RowScope.() -> Unit = {
                // Trailing toolbar items ("trailingItems", evented as
                // "trailingItem:<i>"); the legacy single "trailing" param is
                // the fallback for older bundles.
                val trailingItems = p.str("trailingItems")
                if (trailingItems.isNotEmpty()) {
                    val symbols = p.str("trailingSymbols").split("\n")
                    val labels = p.str("trailingLabels").split("\n")
                    val prominent = p.str("prominent").split("\n")
                    val disabled = p.str("trailingDisabled").split("\n")
                    val principal = p.str("principal").toIntOrNull() ?: -1
                    val menus = barMenus(p, "trailing")
                    val fonts = p.str("trailingFonts").split("\n")
                    val styles = barItemStyles(p, "trailing")
                    Row(Modifier.padding(end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                        trailingItems.split("\n").forEachIndexed { i, title ->
                            // The principal item sits in the title slot (its own view, or its words).
                            if (i == principal) return@forEachIndexed
                            IsoBarItem(title, symbols.getOrNull(i) ?: "", labels.getOrNull(i) ?: "", prominent.getOrNull(i) == "1", disabled.getOrNull(i) == "1",
                                menu = menus.getOrNull(i), onMenu = { j -> events.send(edit, "trailingMenu:$i:$j") },
                                font = fonts.getOrNull(i) ?: "", style = styles.getOrNull(i)) { events.send(edit, "trailingItem:$i") }
                        }
                    }
                } else {
                    val trailing = p.str("trailing")
                    if (trailing.isNotEmpty()) {
                        TextButton(onClick = { events.send(edit, "trailing") }) { Text(trailing) }
                    }
                }
            }
            // Material's top app bar: the title at the start, beside the way
            // back, as Android's are; a principal item (the app's own view,
            // an avatar) keeps the middle. The navigation stack places it
            // (below the status bar) and draws the scroll edge behind it.
            if (LocalPrincipalView.current != null || (p.str("principal").toIntOrNull() ?: -1) >= 0) {
                CenterAlignedTopAppBar(
                    windowInsets = WindowInsets(0, 0, 0, 0),
                    colors = TopAppBarDefaults.centerAlignedTopAppBarColors(containerColor = Color.Transparent, scrolledContainerColor = Color.Transparent),
                    title = barTitle, navigationIcon = barNavigation, actions = barActions,
                )
            } else {
                TopAppBar(
                    windowInsets = WindowInsets(0, 0, 0, 0),
                    colors = TopAppBarDefaults.topAppBarColors(containerColor = Color.Transparent, scrolledContainerColor = Color.Transparent),
                    title = barTitle, navigationIcon = barNavigation, actions = barActions,
                )
            }
        }
        "tabbar" -> NavigationBar {
            val count = p.str("count").toIntOrNull() ?: 0
            val selected = p.str("selected").toIntOrNull() ?: 0
            for (i in 0 until count) {
                NavigationBarItem(
                    selected = i == selected,
                    onClick = { events.send(edit, "$i") },
                    icon = {
                        val icon = p.str("icon$i")
                        val bitmap = if (icon.isEmpty()) null else HostServices.imageBitmap(icon, false)
                        // A tab's SF Symbol (`Tab(_:systemImage:)`, a `.tabItem`'s
                        // Label), drawn from the symbol table in the bar's colours.
                        val symbol = p.str("symbol$i")
                        val entry = Symbols.named(symbol)
                        val picture = @Composable {
                            if (bitmap != null) {
                                Icon(
                                    bitmap.asImageBitmap(),
                                    contentDescription = p.str("label$i"),
                                    modifier = Modifier.size(24.dp),
                                    tint = Color.Unspecified,
                                )
                            } else if (entry != null) {
                                val vector = remember(symbol) { symbolVector(entry) }
                                Icon(vector, contentDescription = p.str("label$i"), modifier = Modifier.size(24.dp))
                            } else {
                                Spacer(Modifier.size(24.dp))
                            }
                        }
                        // The tab's `.badge`: Material's, at the icon's corner.
                        val badge = p.str("badge$i")
                        if (badge.isEmpty()) picture() else BadgedBox(badge = { Badge { Text(badge) } }) { picture() }
                    },
                    label = { Text(p.str("label$i")) },
                )
            }
        }
        "search" -> IsoTextField(
            id = edit,
            value = n.vText,
            placeholder = p.str("prompt").ifEmpty { "Search" },
            editID = edit,
            search = true,
            modifier = m,
        )
        "toggle" -> Switch(
            checked = n.vText == "1",
            onCheckedChange = { events.send(edit, if (it) "1" else "0") },
            enabled = n.params.str("disabled") != "1",
            modifier = m,
            // `.tint`: the switch's colour while it is on.
            colors = hexColorOf(p.str("tint"))?.let { SwitchDefaults.colors(checkedTrackColor = it) } ?: SwitchDefaults.colors(),
        )
        "picker" -> {
            val enabled = p.str("disabled") != "1"
            // An open picker must close when it becomes disabled and
            // stay closed when the field is enabled again.
            var open by remember(enabled) { mutableStateOf(false) }
            val labels = n.options ?: emptyList()
            val selected = n.vText.toIntOrNull()
            val label = if (view == "picker") {
                selected?.let { labels.getOrNull(it) } ?: n.vText
            } else {
                n.vText.ifEmpty { labels.firstOrNull() ?: "" }
            }
            // A picker in a Form's or a List's row (`formRow`): its title
            // leading, the menu trailing, as SwiftUI draws it there; a
            // segmented one is Material's segmented buttons, across the row.
            val inRow = view == "picker" && p.str("formRow") == "1"
            val pickerStyle = p.str("style")
            if (view == "picker" && pickerStyle == "segmented") {
                SingleChoiceSegmentedButtonRow(if (inRow) m.fillMaxWidth() else m) {
                    labels.forEachIndexed { index, option ->
                        SegmentedButton(
                            selected = index == selected,
                            onClick = { events.send(edit, "$index") },
                            enabled = enabled,
                            shape = SegmentedButtonDefaults.itemShape(index, labels.size),
                        ) { Text(option, maxLines = 1) }
                    }
                }
                return
            }
            // `.pickerStyle(.inline)`: the choices themselves, a row each,
            // Material's single choice: a radio button and its label. In a
            // row the picker's own label comes first. TalkBack hears it once,
            // as the name of the group, whether it is shown or not.
            if (view == "picker" && pickerStyle == "inline") {
                val heading = if (inRow && p.str("labelsHidden") != "1") p.str("title") else ""
                val name = if (p.has("a11yLabel")) "" else p.str("title")
                Column(m.fillMaxWidth().selectableGroup().then(
                    if (name.isNotEmpty()) Modifier.semantics { contentDescription = name } else Modifier)) {
                    if (heading.isNotEmpty()) {
                        Row(Modifier.heightIn(min = 48.dp).clearAndSetSemantics { }, verticalAlignment = Alignment.CenterVertically) {
                            Text(heading, style = TextStyle(fontSize = 17.sp, color = MaterialTheme.colorScheme.onSurface))
                        }
                    }
                    labels.forEachIndexed { index, option ->
                        Row(
                            Modifier.fillMaxWidth().heightIn(min = 48.dp)
                                .selectable(selected = index == selected, enabled = enabled,
                                    role = Role.RadioButton, onClick = { events.send(edit, "$index") }),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            RadioButton(selected = index == selected, onClick = null, enabled = enabled)
                            Text(option, Modifier.padding(start = 12.dp), style = TextStyle(fontSize = 17.sp, color = MaterialTheme.colorScheme.onSurface))
                        }
                    }
                }
                return
            }
            val title = if (inRow && (pickerStyle.isEmpty() || pickerStyle == "menu") && p.str("labelsHidden") != "1") {
                p.str("title")
            } else {
                ""
            }
            Row(if (title.isNotEmpty()) m.fillMaxWidth() else m, verticalAlignment = Alignment.CenterVertically) {
                if (title.isNotEmpty()) {
                    Text(title, Modifier.weight(1f), style = TextStyle(fontSize = 17.sp, color = MaterialTheme.colorScheme.onSurface))
                }
                Box {
                    TextButton(onClick = { open = true }, enabled = enabled) {
                        Text(label)
                        Icon(Icons.Filled.ArrowDropDown, contentDescription = null)
                    }
                    DropdownMenu(expanded = enabled && open, onDismissRequest = { open = false }) {
                        labels.forEachIndexed { index, option ->
                            DropdownMenuItem(
                                text = { Text(option) },
                                enabled = enabled,
                                onClick = {
                                    open = false
                                    events.send(edit, "$index")
                                },
                                trailingIcon = if (view == "picker" && index == selected) {
                                    { Icon(Icons.Filled.Check, contentDescription = null) }
                                } else {
                                    null
                                },
                            )
                        }
                    }
                }
            }
        }
        "datepicker" -> {
            // The components asked for: a date button, a time button, or both,
            // each labelled in the locale's own format (java.text: java.time
            // is API 26) and opening Material's picker. A date goes back as
            // "yyyy-MM-dd", a time as "time:HH:mm"; the core keeps the rest.
            val params = n.params
            val parts = (params?.str("components") ?: "").ifEmpty { "date" }.split(",")
            val iso = n.vText
            val time = params?.str("time") ?: ""
            val utc = java.util.TimeZone.getTimeZone("UTC")
            // The dialog's days are midnights UTC.
            val utcDay = java.text.SimpleDateFormat("yyyy-MM-dd", java.util.Locale.US).apply {
                timeZone = utc
                isLenient = false
            }
            val dayMillis = try {
                utcDay.parse(iso)?.time
            } catch (_: Exception) {
                null
            }
            val dateLabel = dayMillis?.let {
                java.text.DateFormat.getDateInstance(java.text.DateFormat.MEDIUM).apply { timeZone = utc }
                    .format(java.util.Date(it))
            } ?: iso.ifEmpty { "Pick a date" }
            val hour = time.substringBefore(":").toIntOrNull() ?: 0
            val minute = time.substringAfter(":", "").toIntOrNull() ?: 0
            val timeLabel = java.text.DateFormat.getTimeInstance(java.text.DateFormat.SHORT).apply { timeZone = utc }
                .format(java.util.Date((hour * 60L + minute) * 60_000L))
            var openDate by remember { mutableStateOf(false) }
            var openTime by remember { mutableStateOf(false) }
            val enabled = params?.str("disabled") != "1"
            // Its label leads and its value trails, as on the iPhone.
            val title = if (params?.str("labelsHidden") == "1") "" else params?.str("title") ?: ""
            Row(if (title.isNotEmpty()) m.fillMaxWidth() else m,
                horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                if (title.isNotEmpty()) {
                    Text(title, Modifier.weight(1f), style = TextStyle(fontSize = 17.sp, color = MaterialTheme.colorScheme.onSurface))
                }
                if ("date" in parts) TextButton(onClick = { openDate = true }, enabled = enabled) { Text(dateLabel) }
                if ("time" in parts) TextButton(onClick = { openTime = true }, enabled = enabled) { Text(timeLabel) }
            }
            if (openDate) {
                // A range's days alone can be picked, and its years are the
                // ones listed.
                val first = params?.str("minDate")?.let { day -> utcDay.runCatching { parse(day)?.time }.getOrNull() }
                val last = params?.str("maxDate")?.let { day -> utcDay.runCatching { parse(day)?.time }.getOrNull() }
                fun yearOf(day: Long) = java.util.Calendar.getInstance(utc).apply { timeInMillis = day }.get(java.util.Calendar.YEAR)
                val years = (first?.let(::yearOf) ?: DatePickerDefaults.YearRange.first)..(last?.let(::yearOf) ?: DatePickerDefaults.YearRange.last)
                val state = rememberDatePickerState(
                    initialSelectedDateMillis = dayMillis,
                    yearRange = years,
                    selectableDates = object : SelectableDates {
                        override fun isSelectableDate(utcTimeMillis: Long) =
                            (first == null || utcTimeMillis >= first) && (last == null || utcTimeMillis <= last)
                        override fun isSelectableYear(year: Int) = year in years
                    },
                )
                DatePickerDialog(
                    onDismissRequest = { openDate = false },
                    confirmButton = {
                        TextButton(onClick = {
                            openDate = false
                            state.selectedDateMillis?.let { millis ->
                                events.send(edit, utcDay.format(java.util.Date(millis)))
                            }
                        }) { Text("OK") }
                    },
                    dismissButton = {
                        TextButton(onClick = { openDate = false }) { Text("Cancel") }
                    },
                ) { DatePicker(state) }
            }
            if (openTime) {
                val context = LocalContext.current
                val state = rememberTimePickerState(
                    initialHour = hour, initialMinute = minute,
                    is24Hour = android.text.format.DateFormat.is24HourFormat(context),
                )
                AlertDialog(
                    onDismissRequest = { openTime = false },
                    confirmButton = {
                        TextButton(onClick = {
                            openTime = false
                            events.send(edit, "time:%02d:%02d".format(java.util.Locale.US, state.hour, state.minute))
                        }) { Text("OK") }
                    },
                    dismissButton = {
                        TextButton(onClick = { openTime = false }) { Text("Cancel") }
                    },
                    text = { TimePicker(state = state) },
                )
            }
        }
        "image" -> IsoImage(n.vText, n.vText.startsWith("http"), m, scaling = null)
        "webview" -> {
            // A web view (IsomerPageWebView: a WebPage's loads and commands,
            // its state reported back as the view's value).
            val context = LocalContext.current
            val webParams = remember(n.params) { n.params.toJson() }
            val ephemeral = webParams?.optString("ephemeral") == "1"
            // It fills the height it's given, as SwiftUI's WebView does (the
            // core lays it out so: IsomerHostViewKinds.fillHeight). Wrapping
            // its page's content height left the page centred in its box, a
            // blank band above it (under a navigation bar, for a web view
            // that is the screen). Unbounded, as in a scroll, fillMaxHeight
            // does nothing and the page keeps its own height.
            key(ephemeral) {
                val web = remember { IsomerPageWebView(context, ephemeral) }
                web.report = { events.send(edit, it) }
                AndroidView(
                    factory = { web.webView },
                    update = { web.update(n.vText, webParams) },
                    onRelease = { web.close() },
                    modifier = m.fillMaxWidth().fillMaxHeight(),
                )
            }
        }
        "video" -> Surface(
            m.fillMaxWidth().clickable { HostServices.openUrl(n.vText) },
            shape = RoundedCornerShape(12.dp),
            color = Color(0f, 0f, 0f, 0.06f),
        ) {
            Column(
                Modifier.padding(20.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Icon(Icons.Filled.PlayArrow, contentDescription = null, Modifier.size(36.dp))
                Text("Open video", color = MaterialTheme.colorScheme.primary)
            }
        }
        else -> {
            // An app-authored representable: the composable the app
            // registered for the view's kind (AppHostViews).
            val factory = AppHostViews.factories[view]
            if (factory != null) {
                // (An app's factory takes the node as JSON, its API.)
                factory(remember(n) { n.toJson() }, m, edit)
                return
            }
            // Representables (`android:<hint>`): a plain platform text input,
            // matching the GL path's EditText representable example.
            if (view.startsWith("android:")) {
                var local by remember(edit) { mutableStateOf(n.vText) }
                BasicTextField(
                    value = local,
                    onValueChange = {
                        local = it
                        events.send(edit, it)
                    },
                    modifier = m
                        .background(Color(0f, 0f, 0f, 0.06f), RoundedCornerShape(8.dp))
                        .padding(10.dp),
                )
            } else {
                Box(m)
            }
        }
    }
}

/** An alert action's role as the tree says it ("cancel", "destructive"):
 *  on the button's node, or on the one node it wraps. */
private fun alertActionRole(n: UNode): String {
    var node: UNode? = n
    while (node != null) {
        node.attrs.params.str("role")?.takeIf { it.isNotEmpty() }?.let { return it }
        node = node.children.singleOrNull()
    }
    return ""
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun IsoPresentation(n: UNode) {
    val events = LocalIsoEvents.current
    // A request: the system's own picker (MediaPickerHost), answered with
    // the copied files' paths (or, saving, where the file went); nothing is
    // drawn.
    n.attrs.params.takeIf { it.has("request") }?.let { p ->
        val result = p.str("result")
        LaunchedEffect(n.attrs.dismiss) {
            if (p.str("request") == "export") {
                MediaPickerHost.export(p.str("name"), p.str("type"), p.str("data")) { events.send(result, it) }
            } else {
                MediaPickerHost.request(p.str("request"), p.str("accept"), p.str("multiple") == "1") { events.send(result, it) }
            }
        }
        return
    }
    val dismiss = n.attrs.dismiss
    if (n.attrs.style == "alert") {
        val title = n.attrs.title
        val message = n.attrs.message
        // A dialog goes at a tap beside it; an alert waits for a button.
        val leaving = androidx.compose.ui.window.DialogProperties(dismissOnClickOutside = n.attrs.params.str("nodismiss") != "1")
        // The actions in Material's order, by their roles (the guest's
        // `Button(role: .cancel)`): two, one of them dismissive, sit side by
        // side at the dialog's end, the dismissive one first ("Later",
        // "Open Sign-In Page"); more stack, the dismissive ones last, as
        // Android's own stacked dialogs put them.
        // The guest's actions arrive in one stack (its ViewBuilder's): look
        // through it to the buttons.
        val wrapper = n.children.singleOrNull()?.takeIf { it.children.size > 1 && it.attrs.params.has("button") != true }
        val actions = (wrapper?.children ?: n.children).withIndex().toList()
        val dismissive = actions.filter { alertActionRole(it.value) == "cancel" }
        val confirming = actions.filter { alertActionRole(it.value) != "cancel" }
        if (actions.size == 2 && dismissive.size == 1) {
            val (ci, c) = confirming.single()
            val (di, d) = dismissive.single()
            AlertDialog(
                onDismissRequest = { events.send(dismiss, "") },
                properties = leaving,
                // Each with a Material text button's padding around its label.
                confirmButton = { key(childKey(c, ci)) { IsoNode(c, Modifier.padding(horizontal = 12.dp, vertical = 8.dp), boundedW = false, boundedH = false) } },
                dismissButton = { key(childKey(d, di)) { IsoNode(d, Modifier.padding(horizontal = 12.dp, vertical = 8.dp), boundedW = false, boundedH = false) } },
                title = if (title.isEmpty()) null else ({ Text(title) }),
                text = if (message.isEmpty()) null else ({ Text(message) }),
            )
            return
        }
        AlertDialog(
            onDismissRequest = { events.send(dismiss, "") },
            properties = leaving,
            confirmButton = {},
            title = if (title.isEmpty()) null else ({ Text(title) }),
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    if (message.isNotEmpty()) Text(message)
                    Column(
                        Modifier.fillMaxWidth(),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        for ((i, c) in confirming + dismissive) key(childKey(c, i)) { IsoNode(c, Modifier, boundedW = true, boundedH = false) }
                    }
                }
            },
        )
    } else {
        // A plain SwiftUI sheet presents at the LARGE detent — a full-height
        // card whose content gets the whole height (Spacer()/minHeight
        // layouts depend on it) — and shows no drag indicator. The guest
        // declares no detents yet, so partial expansion never applies.
        val params = n.attrs.params
        val cover = params.str("cover") == "1"
        val detents = params.str("detents", "large").split(",")
        val grabber = params.str("grabber", "1") != "0" && !cover
        val greedy = n.children.firstOrNull()?.attrs?.let { it.growH || it.expandH } ?: false
        if (cover) {
            // `.fullScreenCover`: the content IS the screen.
            Box(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.surface)) {
                // A screen of its own: its chrome takes the safe area.
                val main = n.children.singleOrNull()
                if (main != null) {
                    SafeAreaScreen(main) { IsoNode(main, Modifier, boundedW = true, boundedH = true) }
                } else Column(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.systemBars)) {
                    for ((i, c) in n.children.withIndex()) key(childKey(c, i)) { IsoNode(c, Modifier, boundedW = true, boundedH = true) }
                }
            }
        } else {
            // `.presentationDetents([.medium, .large])` rests half-open first;
            // the grabber follows `.presentationDragIndicator`. Growing content
            // (a NavigationStack / List / Form) runs edge to edge.
            // `.interactiveDismissDisabled()`: no drag or scrim tap puts it
            // away (a zoomed image pans instead); Back still does, as
            // Android's way out of anything.
            val noDismiss = params.str("nodismiss") == "1"
            // A sheet holding a grouped list (a Form) is the list's grouped
            // ground all the way up, behind the drag handle too; any other
            // sheet the raised surface of an iPhone's sheet.
            val dark = isSystemInDarkTheme()
            val ground = backdropColor(n.children.firstOrNull()) ?: if (dark) Color(0xFF1C1C1E) else Color.White
            // Half-open only where there is the height for it: on a phone
            // in landscape (a compact height) a `.medium` sheet opens whole,
            // as iOS shows one there; half of it was little more than its
            // title bar. Keyed on it, so a turn of the phone starts the sheet
            // afresh (a half-open state saved in portrait can't be restored
            // into a sheet that has none).
            val compactHeight = LocalConfiguration.current.screenHeightDp < 480
            // Material centres the sheet (at most 640dp) on the whole window;
            // a navigation bar or cutout beside the screen (three-button
            // navigation in landscape) is taken off first, as SafeAreaScreen
            // takes it off a screen, so the sheet centres on the app's area
            // and stops short of the bar.
            val density = LocalDensity.current
            val direction = LocalLayoutDirection.current
            val sides = WindowInsets.navigationBars.union(WindowInsets.displayCutout)
            val left = with(density) { sides.getLeft(density, direction).toDp() }
            val right = with(density) { sides.getRight(density, direction).toDp() }
            key(compactHeight) {
            ModalBottomSheet(
                onDismissRequest = { events.send(dismiss, "") },
                // Below the status bar, as a sheet sits on a phone.
                modifier = Modifier.statusBarsPadding().absolutePadding(left = left, right = right).padding(top = 8.dp),
                containerColor = ground,
                sheetState = rememberModalBottomSheetState(
                    skipPartiallyExpanded = !detents.contains("medium") || compactHeight,
                    confirmValueChange = { !noDismiss || it != SheetValue.Hidden },
                ),
                dragHandle = if (grabber) ({ BottomSheetDefaults.DragHandle() }) else null,
            ) {
                if (noDismiss) BackHandler { events.send(dismiss, "") }
                // The sheet sits below the status bar and pads for the
                // navigation bar itself: nothing inside takes a safe area.
                CompositionLocalProvider(LocalSafeArea provides EdgeInsets(), LocalGround provides ground) {
                Column(
                    Modifier.fillMaxWidth().fillMaxHeight().padding(if (greedy) 0.dp else 16.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(if (greedy) 0.dp else 8.dp),
                ) {
                    for ((i, c) in n.children.withIndex()) key(childKey(c, i)) { IsoNode(c, Modifier, boundedW = true, boundedH = true) }
                }
                }
            }
            }
        }
    }
}


/** A 24x24 outline icon from the portable symbol table (Lucide path data);
 *  a filled badge keeps its glyph in the contrasting colour. The vector is
 *  black; `Icon` tints it. */
internal fun symbolVector(symbol: Symbol, glyph: Color = Color.White, badge: Color = Color.Black): ImageVector {
    val builder = ImageVector.Builder(defaultWidth = 24.dp, defaultHeight = 24.dp, viewportWidth = 24f, viewportHeight = 24f)
        .addPath(
            pathData = PathParser().parsePathString(symbol.d).toNodes(),
            fill = if (symbol.filled) SolidColor(badge) else null,
            stroke = SolidColor(badge),
            strokeLineWidth = if (symbol.filled) 1.5f else 2f,
            strokeLineCap = StrokeCap.Round,
            strokeLineJoin = StrokeJoin.Round,
        )
    if (symbol.inner.isNotEmpty()) {
        builder.addPath(
            pathData = PathParser().parsePathString(symbol.inner).toNodes(),
            // A closed glyph (play.circle.fill's triangle) is cut out whole.
            fill = if (symbol.inner.trimEnd().endsWith("z", ignoreCase = true)) SolidColor(glyph) else null,
            stroke = SolidColor(glyph),
            strokeLineWidth = 2.2f,
            strokeLineCap = StrokeCap.Round,
            strokeLineJoin = StrokeJoin.Round,
        )
    }
    return builder.build()
}


/** One row action as the guest encodes it: index␞title␞symbol␞d?␞tint␞1? (disabled)␞subtitle? per item, ␟ between. */
internal data class RowAction(
    val index: Int, val title: String, val symbol: String, val destructive: Boolean, val disabled: Boolean = false,
    val tint: String = "", val subtitle: String = "",
)

internal fun decodeRowActions(text: String): List<RowAction> =
    text.split("\u001f").filter { it.isNotEmpty() }.map { part ->
        val f = part.split("\u001e")
        RowAction(f.getOrNull(0)?.toIntOrNull() ?: 0, f.getOrNull(1) ?: "", f.getOrNull(2) ?: "", f.getOrNull(3) == "d", f.getOrNull(5) == "1",
            f.getOrNull(4) ?: "", f.getOrNull(6) ?: "")
    }

/** A concatenated Text's spans: `length:flags[:r,g,b,a]` per run, ";" between (flags ⊂ b i m u s t). */
/** `size`: the text's own, which a run's (`z34`) is a multiple of. */
internal fun styledRuns(text: String, encoded: String, size: Double = 17.0): AnnotatedString = buildAnnotatedString {
    var at = 0
    for (part in encoded.split(";")) {
        val fields = part.split(":")
        val length = fields.getOrNull(0)?.toIntOrNull() ?: 0
        val flags = fields.getOrNull(1) ?: ""
        val end = minOf(text.length, at + length)
        val slice = text.substring(minOf(at, text.length), end)
        at = end
        val decorations = mutableListOf<TextDecoration>()
        if ('u' in flags) decorations.add(TextDecoration.Underline)
        if ('s' in flags) decorations.add(TextDecoration.LineThrough)
        val color = fields.getOrNull(2)?.split(",")?.mapNotNull { it.toFloatOrNull() }
        withStyle(SpanStyle(
            fontSize = numberAfter(flags, 'z')?.let { (it / size).em } ?: TextUnit.Unspecified,
            fontWeight = numberAfter(flags, 'w')?.let { FontWeight(it.toInt().coerceIn(1, 1000)) }
                ?: if ('b' in flags) FontWeight.SemiBold else null,
            fontStyle = if ('i' in flags) FontStyle.Italic else null,
            fontFamily = if ('m' in flags) FontFamily.Monospace else null,
            fontFeatureSettings = if ('t' in flags) "tnum" else null,
            textDecoration = if (decorations.isEmpty()) null else TextDecoration.combine(decorations),
            color = if (color != null && color.size >= 3) Color(color[0], color[1], color[2], color.getOrNull(3) ?: 1f) else Color.Unspecified,
        )) { append(slice) }
    }
}

/** The number after a run's flag (`w600`, `z34.5`), or null. */
private fun numberAfter(flags: String, flag: Char): Double? {
    val at = flags.indexOf(flag)
    if (at < 0) return null
    return flags.substring(at + 1).takeWhile { it.isDigit() || it == '.' }.toDoubleOrNull()
}

/** `.contextMenu`: a long press opens the items as a drop-down at the box. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun IsoContextMenuBox(n: UNode, m: Modifier, bw: Boolean, bh: Boolean) {
    val events = LocalIsoEvents.current
    val params = n.attrs.params
    val items = decodeRowActions(params.str("ctxitems"))
    val id = params.str("ctxmenu")
    var open by remember { mutableStateOf(false) }
    // Only a long press is the menu's: a tap goes through to what holds
    // the box (a list row's selection), which a click handler here stole.
    Box(m.onLongPressObserving { open = true }) {
        for ((i, c) in n.children.withIndex()) key(childKey(c, i)) { IsoNode(c, boxChildModifier(c), bw, bh) }
        IsoDropdown(open, items, params.str("ctxlayout"), { open = false }) { events.send(id, "${it.index}") }
    }
}

/** Calls [onLongPress] when the pointer is held still for the long-press
 *  time, and only then consumes the rest of that gesture: a tap is left
 *  unconsumed, so an enclosing clickable (a list row) still gets it. */
// `.matchedGeometryEffect`, as the web's FLIP: each key's last bounds in
// the window; a node that appears with a key another node had (the other
// gone, or going, in the same change) starts at that node's bounds and moves
// to its own. "matchProps" 1 moves without resizing, 2 resizes in place.
private val matchedFrames = mutableMapOf<String, androidx.compose.ui.geometry.Rect>()

private fun Modifier.matchedGeometry(key: String, properties: String): Modifier = composed {
    val shift = remember(key) {
        androidx.compose.animation.core.Animatable(Offset.Zero, Offset.VectorConverter)
    }
    val stretch = remember(key) {
        androidx.compose.animation.core.Animatable(Offset(1f, 1f), Offset.VectorConverter)
    }
    val placed = remember(key) { booleanArrayOf(false) }
    val scope = androidx.compose.runtime.rememberCoroutineScope()
    onGloballyPositioned { coordinates ->
        val bounds = coordinates.boundsInRoot()
        val from = matchedFrames[key]
        if (!placed[0] && from != null && from != bounds && bounds.width > 0f && bounds.height > 0f) {
            val moves = properties != "2"
            val resizes = properties != "1"
            val start = Offset(if (moves) from.left - bounds.left else 0f, if (moves) from.top - bounds.top else 0f)
            val scale = Offset(if (resizes) from.width / bounds.width else 1f, if (resizes) from.height / bounds.height else 1f)
            // Undispatched: at the old bounds before this frame draws.
            scope.launch(start = kotlinx.coroutines.CoroutineStart.UNDISPATCHED) {
                shift.snapTo(start)
                stretch.snapTo(scale)
                launch { shift.animateTo(Offset.Zero, androidx.compose.animation.core.tween(350)) }
                stretch.animateTo(Offset(1f, 1f), androidx.compose.animation.core.tween(350))
            }
        }
        placed[0] = true
        matchedFrames[key] = bounds
    }.graphicsLayer {
        transformOrigin = androidx.compose.ui.graphics.TransformOrigin(0f, 0f)
        translationX = shift.value.x
        translationY = shift.value.y
        scaleX = stretch.value.x
        scaleY = stretch.value.y
    }
}

private fun Modifier.onLongPressObserving(onLongPress: () -> Unit): Modifier = pointerInput(Unit) {
    awaitEachGesture {
        val down = awaitFirstDown(requireUnconsumed = false)
        val released = withTimeoutOrNull(viewConfiguration.longPressTimeoutMillis) {
            while (true) {
                val event = awaitPointerEvent()
                val change = event.changes.firstOrNull { it.id == down.id } ?: break
                if (!change.pressed) break
                if ((change.position - down.position).getDistance() > viewConfiguration.touchSlop) break
            }
            true
        }
        if (released == null) {
            onLongPress()
            while (true) {
                val event = awaitPointerEvent()
                event.changes.forEach { it.consume() }
                if (event.changes.none { it.pressed }) break
            }
        }
    }
}

/** `.swipeActions`: the content slides with a horizontal drag and the buttons
 *  show in the space it leaves; a full swipe performs the first one. */
@Composable
private fun IsoSwipeRow(n: UNode, m: Modifier, bw: Boolean, bh: Boolean) {
    val events = LocalIsoEvents.current
    val params = n.attrs.params
    val leading = decodeRowActions(params.str("swipeLeading"))
    val trailing = decodeRowActions(params.str("swipeTrailing"))
    val full = params.str("swipeFull") == "1"
    val id = params.str("swipe")
    val density = LocalDensity.current.density
    val buttonWidth = 84f * density
    var offset by remember { mutableStateOf(0f) }
    var rowWidth by remember { mutableStateOf(0f) }
    val perform: (RowAction) -> Unit = { offset = 0f; events.send(id, "${it.index}") }
    Box(m.fillMaxWidth().onSizeChanged { rowWidth = it.width.toFloat() }.pointerInput(leading, trailing) {
        detectHorizontalDragGestures(
            onDragEnd = {
                val w = rowWidth
                when {
                    offset < 0 && trailing.isNotEmpty() && full && -offset > w * 0.6f -> perform(trailing[0])
                    offset < 0 && trailing.isNotEmpty() -> offset = if (-offset > buttonWidth * trailing.size * 0.5f) -buttonWidth * trailing.size else 0f
                    offset > 0 && leading.isNotEmpty() && full && offset > w * 0.6f -> perform(leading[0])
                    offset > 0 && leading.isNotEmpty() -> offset = if (offset > buttonWidth * leading.size * 0.5f) buttonWidth * leading.size else 0f
                    else -> offset = 0f
                }
            },
            onHorizontalDrag = { _, dragAmount ->
                var next = offset + dragAmount
                if (next < 0 && trailing.isEmpty()) next = 0f
                if (next > 0 && leading.isEmpty()) next = 0f
                offset = next
            },
        )
    }) {
        @Composable fun actionButton(item: RowAction, index: Int, trailingSide: Boolean) {
            val color = when {
                item.destructive -> Color(0xFFFF383C)
                index == 0 -> if (trailingSide) Color(0xFFFF8D28) else Color(0xFF34C759)
                else -> Color(0xFF8E8E93)
            }
            Column(
                Modifier.width(84.dp).fillMaxHeight().background(color).clickable { perform(item) },
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.Center,
            ) {
                Symbols.named(item.symbol)?.let { Icon(symbolVector(it), contentDescription = null, tint = Color.White, modifier = Modifier.size(20.dp)) }
                Text(item.title, color = Color.White, fontSize = 13.sp)
            }
        }
        if (offset > 0) Row(Modifier.matchParentSize(), horizontalArrangement = Arrangement.Start) { leading.forEachIndexed { i, it -> actionButton(it, i, false) } }
        if (offset < 0) Row(Modifier.matchParentSize(), horizontalArrangement = Arrangement.End) { trailing.forEachIndexed { i, it -> actionButton(it, i, true) } }
        // The row's content slides over its actions: as wide as the cell,
        // on the cell's own ground (and with the cell's padding, so the
        // whole cell moves, as iOS's does).
        val container = LocalRowContainer.current.takeIf { it.isSpecified } ?: MaterialTheme.colorScheme.surface
        Box(Modifier.offset { IntOffset(offset.roundToInt(), 0) }.fillMaxWidth().background(container).padding(LocalSwipePadding.current)) {
            CompositionLocalProvider(LocalSwipePadding provides PaddingValues(0.dp)) {
                for ((i, c) in n.children.withIndex()) key(childKey(c, i)) { IsoNode(c, boxChildModifier(c), bw, bh) }
            }
        }
    }
}


/** The views with an `.id` inside the nearest vertical scroll, by id, where
 *  they were last laid out. */
private val LocalScrollTargets = compositionLocalOf<HashMap<String, LayoutCoordinates>?> { null }

/** Inside a scroll (a ScrollView, a List, a horizontal one): what moves with
 *  every frame of a scroll there, a geometry reader's place among it. */
private val LocalInScroll = compositionLocalOf { false }

/** A vertical ScrollView. It honours `ScrollViewProxy.scrollTo(id, anchor:)`
 *  (the core sends the latest request, "id|tick|anchor", to every scroll; the
 *  one holding that id brings it to the anchor once per request, after the
 *  layout that carries it) and `.defaultScrollAnchor(.bottom)` (it opens at
 *  the bottom and stays there while content grows, until the reader scrolls
 *  up, as a chat log does). */
@Composable
private fun IsoVerticalScroll(n: UNode, m: Modifier, bw: Boolean) {
    val events = LocalIsoEvents.current
    val params = n.attrs.params
    val column = n.children.singleOrNull()
    if (params?.str("list") == "1" && column != null &&
        column.attrs.kind == "stack" && column.attrs.axis == "v") {
        IsoLazyList(n, column, m, bw)
        return
    }
    val request = params?.str("scrollTo") ?: ""
    val bottomAnchored = params?.str("anchor") == "bottom"
    val state = rememberScrollState()
    val targets = remember { HashMap<String, LayoutCoordinates>() }
    val viewport = remember { arrayOfNulls<LayoutCoordinates>(1) }
    val applied = remember { arrayOf("") }
    if (bottomAnchored) {
        var pinned by remember { mutableStateOf(true) }
        // Only the reader's own drags move the pin (see IsoLazyList).
        LaunchedEffect(state) {
            var dragged = false
            launch {
                state.interactionSource.interactions.collect {
                    if (it is DragInteraction.Start) { dragged = true; pinned = false }
                }
            }
            snapshotFlow { state.isScrollInProgress }.collect { scrolling ->
                if (!scrolling && dragged) { dragged = false; pinned = state.value >= state.maxValue - 4 }
            }
        }
        LaunchedEffect(state, pinned) {
            if (!pinned) return@LaunchedEffect
            snapshotFlow { state.maxValue }.collect { max ->
                if (state.value != max) state.scrollTo(max)
            }
        }
    }
    if (request.isNotEmpty()) {
        LaunchedEffect(request) {
            val parts = request.split("|")
            if (parts.size < 3 || applied[0] == parts[1]) return@LaunchedEffect
            // The target may land a frame or two after the request does.
            repeat(10) {
                withFrameNanos { }
                val target = targets[parts[0]]
                val box = viewport[0]
                if (target != null && target.isAttached && box != null && box.isAttached) {
                    applied[0] = parts[1]
                    val r = box.localBoundingBoxOf(target, clipBounds = false)
                    val h = box.size.height.toFloat()
                    val delta = when (parts[2]) {
                        "bottom" -> r.bottom - h
                        "top" -> r.top
                        "center" -> r.top + r.height / 2 - h / 2
                        else -> if (r.top < 0) r.top else if (r.bottom > h) r.bottom - h else 0f
                    }
                    if (delta != 0f) state.scrollTo((state.value + delta.roundToInt()).coerceIn(0, state.maxValue))
                    return@LaunchedEffect
                }
            }
        }
    }
    val insets = scrollInsets(n)
    // `onScrollGeometryChange`: exact here (the scroll state knows its
    // content), in points, reported as it changes.
    val geometryId = params?.str("geometry") ?: ""
    var viewportSize by remember { mutableStateOf(androidx.compose.ui.unit.IntSize.Zero) }
    if (geometryId.isNotEmpty()) {
        val density = LocalDensity.current.density
        LaunchedEffect(state, geometryId) {
            var reported = ""
            snapshotFlow {
                if (viewportSize.height == 0) return@snapshotFlow ""
                fun pt(px: Float) = "%.1f".format(java.util.Locale.ROOT, px / density)
                val top = insets.top.value * density
                val bottom = insets.bottom.value * density
                val content = state.maxValue + viewportSize.height - top - bottom
                listOf(pt(0f), pt(state.value - top), pt(viewportSize.width.toFloat()), pt(content),
                    pt(viewportSize.width.toFloat()), pt(viewportSize.height.toFloat()),
                    pt(top), "0", pt(bottom), "0").joinToString(",")
            }.collect { value ->
                if (value.isNotEmpty() && value != reported) {
                    reported = value
                    events.send(geometryId, value)
                }
            }
        }
    }
    ReportScrollPhase(params?.str("phase") ?: "", state, state.interactionSource)
    ReportScrolledUnder(n, state, reversed = false)
    CompositionLocalProvider(LocalScrollTargets provides targets, LocalSafeArea provides EdgeInsets(), LocalChrome provides EdgeInsets(), LocalEdgeScroll provides null, LocalInScroll provides true,
        // (Wider than the scroll, it lies over both its edges alike.)
        LocalOverflowAlignment provides Alignment.Center) {
        Column(
            m.onGloballyPositioned { viewport[0] = it }.onSizeChanged { viewportSize = it }
                .verticalScroll(state, enabled = n.attrs.params.str("scrollDisabled") != "1")
                .padding(top = insets.top, bottom = insets.bottom),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            for ((i, c) in n.children.withIndex()) key(childKey(c, i)) {
                val stretch = c.attrs.growW && bw
                IsoNode(
                    c, if (stretch) Modifier.fillMaxWidth() else Modifier,
                    boundedW = bw, boundedH = false)
            }
        }
    }
}

/** `onScrollPhaseChange`: the reader's drag is "interacting", the scroll
 *  carrying on after it "decelerating", a scroll nobody dragged (an animated
 *  `scrollTo`) "animating", and a still one "idle". A touch that has not
 *  moved yet is not a drag here, so there is no "tracking". */
@Composable
private fun ReportScrollPhase(
    phaseId: String,
    state: androidx.compose.foundation.gestures.ScrollableState,
    interactions: androidx.compose.foundation.interaction.InteractionSource,
) {
    val events = LocalIsoEvents.current
    if (phaseId.isEmpty()) return
    LaunchedEffect(state, phaseId) {
        var dragging by mutableStateOf(false)
        launch {
            interactions.interactions.collect {
                when (it) {
                    is DragInteraction.Start -> dragging = true
                    is DragInteraction.Stop, is DragInteraction.Cancel -> dragging = false
                }
            }
        }
        var afterDrag = false
        var reported = "idle"
        snapshotFlow { state.isScrollInProgress to dragging }.collect { (scrolling, drag) ->
            val phase = when {
                drag -> "interacting"
                scrolling -> if (afterDrag) "decelerating" else "animating"
                else -> "idle"
            }
            if (drag) afterDrag = true else if (!scrolling) afterDrag = false
            if (phase != reported) {
                reported = phase
                events.send(phaseId, phase)
            }
        }
    }
}

/** Tells the bar pinned over the screen's edge scroll whether content is
 *  under it (scrolled past the top; a list laid out from its bottom has more
 *  above when it can scroll forward). */
@Composable
private fun ReportScrolledUnder(n: UNode, state: androidx.compose.foundation.gestures.ScrollableState, reversed: Boolean) {
    val report = LocalBarScroll.current ?: return
    if (LocalEdgeScroll.current !== n) return
    val under by remember(state, reversed) { derivedStateOf { if (reversed) state.canScrollForward else state.canScrollBackward } }
    SideEffect { report.under = under }
    DisposableEffect(report) { onDispose { report.under = false } }
}

/** A vertical scroll's content insets: the chrome over it when it is the
 *  screen's edge scroll, and any safe area left at its edges (it runs to the
 *  screen's bottom edge when nothing sits below it). */
@Composable
private fun scrollInsets(n: UNode): EdgeInsets {
    val chrome = if (LocalEdgeScroll.current === n) LocalChrome.current else EdgeInsets()
    val safe = LocalSafeArea.current
    return EdgeInsets(chrome.top + safe.top, chrome.bottom + safe.bottom)
}

/** What a child composable is keyed on: its identity from the tree (the
 *  view's, with `ForEach` ids in it), so its state and composition follow it
 *  when siblings come and go; the runtime's own unkeyed nodes by position. */
internal fun childKey(c: UNode, index: Int): Any {
    val key = c.attrs.key
    return if (key.isEmpty()) index else key
}

/** A `List`: a lazy column over its rows, keyed by each row's identity, so
 *  only the rows on screen are composed and laid out and a row keeps its
 *  composition while rows come and go around it (the collection-view model
 *  SwiftUI's List sits on). Honours `ScrollViewProxy.scrollTo` (the row that
 *  holds the target, brought to the anchor) and `.defaultScrollAnchor(.bottom)`
 *  (opens at the end and follows growth until the reader scrolls up). */
@Composable
private fun IsoLazyList(n: UNode, column: UNode, m: Modifier, bw: Boolean) {
    val events = LocalIsoEvents.current
    val params = n.attrs.params
    val request = params?.str("scrollTo") ?: ""
    val bottomAnchored = params?.str("anchor") == "bottom"
    // Its rows, a span of rows off screen standing for each of them
    // (FlatTree.kt's ListRows): the same rows, built or not, as before spans.
    val rows = remember(column.children) { ListRows.of(column.children) }
    // `.defaultScrollAnchor(.bottom)` (a chat): the list is laid out from its
    // bottom (reversed), as chat apps' are. Its end is where it starts, and it
    // stays put while rows arrive or grow at the end, or above it take their
    // heights; a list laid out from the top had to chase its end a frame
    // after each change, and a long thread opening was seen scrolling down.
    // Once anchored, always laid out from the bottom: a chat lets go of the
    // anchor for a moment while a reply comes in (agent_ui's holdTop), and
    // flipping the layout then would throw the list to its other end. A row
    // put in above the last (the status row) is drawn in place at the bottom.
    // `at(i)` is the row drawn at slot i.
    val anchoredOnce = remember { arrayOf(false) }
    if (bottomAnchored) anchoredOnce[0] = true
    val reversed = anchoredOnce[0]
    fun at(slot: Int) = if (reversed) rows.size - 1 - slot else slot
    val state = rememberLazyListState()
    val applied = remember { arrayOf("") }
    // Where the views named by `.id` are, for a request to one inside a row.
    val outerTargets = LocalScrollTargets.current
    val targets = remember(outerTargets) { outerTargets ?: HashMap() }
    val box = remember { arrayOfNulls<LayoutCoordinates>(1) }
    // Lazy rows: a row not built this frame is a placeholder the height it
    // last had (by the row's identity), and the rows shown go back to the
    // guest ("first,last") so it builds around them.
    val heights = remember { HashMap<Any, Int>() }
    val windowId = params?.str("window") ?: ""
    // The guest's row count for this build (as the web host sends it).
    val builtRows by rememberUpdatedState(params?.str("rows") ?: "")
    if (windowId.isNotEmpty()) {
        LaunchedEffect(state, windowId, reversed) {
            var reported = ""
            snapshotFlow {
                val visible = state.layoutInfo.visibleItemsInfo
                val count = state.layoutInfo.totalItemsCount
                // A layout of rows the build has since replaced says nothing.
                if (visible.isEmpty() || (builtRows.isNotEmpty() && builtRows != count.toString())) "" else {
                    val a = if (reversed) count - 1 - visible.first().index else visible.first().index
                    val b = if (reversed) count - 1 - visible.last().index else visible.last().index
                    // With the row count it saw: a report about rows since
                    // replaced (a thread's loading rows, arriving after its
                    // transcript) is dropped, not read as the new rows'.
                    if (builtRows.isEmpty()) "${minOf(a, b)},${maxOf(a, b)}" else "${minOf(a, b)},${maxOf(a, b)},$builtRows"
                }
            }.collect { value ->
                if (value.isNotEmpty() && value != reported) {
                    reported = value
                    events.send(windowId, value)
                }
            }
        }
    }
    // `onScrollGeometryChange`: where the list is scrolled to and how tall
    // its content is (rows not yet measured counted at the measured rows'
    // average), in points, reported as it changes.
    val geometryId = params?.str("geometry") ?: ""
    val listInsets = scrollInsets(n)
    // The rows as of the latest composition: the effect below outlives the
    // composition it started in (a thread's loading rows, then its rows).
    val latestRows by rememberUpdatedState(rows)
    if (geometryId.isNotEmpty()) {
        val density = LocalDensity.current.density
        LaunchedEffect(state, geometryId, reversed) {
            var reported = ""
            snapshotFlow {
                val info = state.layoutInfo
                val visible = info.visibleItemsInfo
                if (visible.isEmpty()) return@snapshotFlow ""
                val all = latestRows
                val count = info.totalItemsCount
                // A layout of rows since replaced: wait for the new one.
                if (count != all.size) return@snapshotFlow ""
                val average = visible.sumOf { it.size }.toFloat() / visible.size
                // Measured rows by slot, the rest at the average.
                fun size(slot: Int): Float {
                    visible.firstOrNull { it.index == slot }?.let { return it.size.toFloat() }
                    val index = if (reversed) all.size - 1 - slot else slot
                    return heights[childKey(all[index], index)]?.toFloat() ?: average
                }
                var content = 0f
                for (slot in 0 until count) content += size(slot)
                var before = 0f
                for (slot in 0 until state.firstVisibleItemIndex) before += size(slot)
                before += state.firstVisibleItemScrollOffset
                val viewport = info.viewportSize.height.toFloat()
                val top = listInsets.top.value * density
                val bottom = listInsets.bottom.value * density
                // From the content's top: a reversed list counts from its end.
                val offset = if (reversed) content + bottom - viewport - before else before - top
                fun pt(px: Float) = "%.1f".format(java.util.Locale.ROOT, px / density)
                listOf(pt(0f), pt(offset), pt(info.viewportSize.width.toFloat()), pt(content),
                    pt(info.viewportSize.width.toFloat()), pt(viewport),
                    pt(top), "0", pt(bottom), "0").joinToString(",")
            }.collect { value ->
                if (value.isNotEmpty() && value != reported) {
                    reported = value
                    events.send(geometryId, value)
                }
            }
        }
    }
    var pinned by remember { mutableStateOf(true) }
    if (reversed) {
        // Only the reader moves the pin: a drag lets go of the end, and where
        // that scroll (and its fling) settles decides whether it is back at
        // the end (slot 0, the bottom).
        LaunchedEffect(state) {
            var dragged = false
            launch {
                state.interactionSource.interactions.collect {
                    if (it is DragInteraction.Start) { dragged = true; pinned = false }
                }
            }
            snapshotFlow { state.isScrollInProgress }.collect { scrolling ->
                if (!scrolling && dragged) { dragged = false; pinned = !state.canScrollBackward }
            }
        }
        // A row put in at the end lands at slot 0, below the row the list
        // keeps in place: while pinned, the end is taken again in the same
        // layout pass.
        val lastKey = rows.lastOrNull()?.let { childKey(it, rows.size - 1) }
        val seenLast = remember { arrayOf<Any?>(null) }
        if (bottomAnchored && pinned && seenLast[0] != null && seenLast[0] != lastKey) state.requestScrollToItem(0)
        seenLast[0] = lastKey
    }
    if (request.isNotEmpty()) {
        LaunchedEffect(request) {
            val parts = request.split("|")
            if (parts.size < 3 || applied[0] == parts[1]) return@LaunchedEffect
            val index = rows.indexOfFirst { holdsScrollTarget(it, parts[0]) }
            if (index < 0) return@LaunchedEffect
            applied[0] = parts[1]
            // The last row to the bottom of a bottom-anchored list: its end,
            // where it already rests while pinned.
            if (reversed && index == rows.size - 1 && parts[2] == "bottom") {
                pinned = true
                state.scrollToItem(0)
                return@LaunchedEffect
            }
            val slot = at(index)
            state.scrollToItem(slot)
            if (!isScrollTarget(rows[index], parts[0])) {
                // A view inside the row: it is what comes to the anchor. The
                // row may take a frame or two to land.
                repeat(10) {
                    withFrameNanos { }
                    val inner = targets[parts[0]]
                    val list = box[0]
                    if (inner != null && inner.isAttached && list != null && list.isAttached) {
                        val r = list.localBoundingBoxOf(inner, clipBounds = false)
                        val top = state.layoutInfo.beforeContentPadding.let { if (reversed) state.layoutInfo.afterContentPadding else it }
                        val bottom = list.size.height - (if (reversed) state.layoutInfo.beforeContentPadding else state.layoutInfo.afterContentPadding)
                        val up = when (parts[2]) {
                            "bottom" -> r.bottom - bottom
                            "top" -> r.top - top
                            "center" -> r.center.y - (top + bottom) / 2f
                            else -> if (r.top < top) r.top - top else if (r.bottom > bottom) r.bottom - bottom else 0f
                        }
                        if (up != 0f) state.scrollBy(if (reversed) -up else up)
                        if (reversed) pinned = !state.canScrollBackward
                        return@LaunchedEffect
                    }
                }
                return@LaunchedEffect
            }
            withFrameNanos { }
            val item = state.layoutInfo.visibleItemsInfo.firstOrNull { it.index == slot } ?: return@LaunchedEffect
            val viewport = state.layoutInfo.viewportEndOffset - state.layoutInfo.viewportStartOffset
            // Where the row is drawn, from the viewport's top (a reversed
            // list measures its rows from the bottom).
            val top = if (reversed) viewport - item.offset - item.size else item.offset
            val bottom = top + item.size
            // How far the content moves up.
            val up = when (parts[2]) {
                "bottom" -> bottom - viewport
                "top" -> top
                "center" -> top + item.size / 2 - viewport / 2
                else -> if (top < 0) top else if (bottom > viewport) bottom - viewport else 0
            }
            if (up != 0) state.scrollBy(if (reversed) -up.toFloat() else up.toFloat())
            if (reversed) pinned = !state.canScrollBackward
        }
    }
    val insets = scrollInsets(n)
    ReportScrollPhase(params?.str("phase") ?: "", state, state.interactionSource)
    ReportScrolledUnder(n, state, reversed)
    // SwiftUI's grouped lists (inset grouped, the automatic style on a
    // phone) are Material's lists in groups: each row knows where it sits in
    // its group (the rows between two headers), for its corners.
    val grouped = isGroupedList(params)
    val places = remember(rows) { if (grouped) groupPlaces(rows) else null }
    CompositionLocalProvider(
        LocalListSeparators provides (params?.str("separators") != "0"),
        LocalSidebarList provides (params?.str("listStyle") == "sidebar"),
        LocalListMinRowHeight provides (params?.str("minRowHeight")?.toFloatOrNull() ?: if (grouped) 56f else 44f),
        LocalSafeArea provides EdgeInsets(), LocalChrome provides EdgeInsets(), LocalEdgeScroll provides null,
        LocalInScroll provides true, LocalScrollTargets provides targets,
    ) {
    LazyColumn((if (grouped) m.background(groupedGround()) else m).onGloballyPositioned { box[0] = it }, state = state, horizontalAlignment = Alignment.Start,
        reverseLayout = reversed,
        // `.scrollDisabled(true)`: laid out the same, not scrollable.
        userScrollEnabled = params?.str("scrollDisabled") != "1",
        // Rows fewer than fill it sit at its top, unless the anchor's
        // alignment role says the bottom (a chat thread's).
        verticalArrangement = if (reversed && params?.str("anchorAlign") == "bottom") Arrangement.Bottom else Arrangement.Top,
        contentPadding = PaddingValues(top = insets.top, bottom = insets.bottom)) {
        items(rows.size, key = { childKey(rows[at(it)], at(it)) }) { slot ->
            val index = at(slot)
            val c = rows[index]
            val key = childKey(c, index)
            if (c.attrs.params.str("placeholder") == "1") {
                val px = heights[key]
                Box(Modifier.fillMaxWidth().then(if (px != null) Modifier.height(with(LocalDensity.current) { px.toDp() }) else Modifier.height(60.dp)))
            } else {
                val stretch = c.attrs.growW && bw
                // The same modifier while the row keeps its identity, so an
                // unchanged row's IsoNode skips.
                val measured = remember(key, stretch) {
                    (if (stretch) Modifier.fillMaxWidth() else Modifier).onSizeChanged { heights[key] = it.height }
                }
                CompositionLocalProvider(LocalRowPlace provides places?.getOrNull(index)) {
                    IsoNode(c, measured, boundedW = bw, boundedH = false)
                }
            }
        }
    }
    }
}

/** `Font.custom`'s families by name and weight, made once (so a
 *  recomposition's TextStyle equals the last one's). */
private val namedFontFamilies = java.util.concurrent.ConcurrentHashMap<String, FontFamily>()

/** A text's typeface: a named one (`Font.custom`: the app's bundled font
 *  by that name, HostServices.bundledTypeface, else the system's), the
 *  design's (`.serif`, `.monospaced`), else the system's. Text measures
 *  and draws with this one family (Compose lays the text out itself).
 *  A named one is made at the text's `weight`: Compose doesn't weight a
 *  family of one Typeface, so `.bold()` would draw it regular; the system
 *  makes a weight the face lacks, as HostServices.configurePaint's
 *  measurement does. */
private fun textFontFamily(params: Params?, weight: Int = 400): FontFamily? {
    val family = params?.str("family") ?: ""
    if (family.isNotEmpty()) return namedFontFamilies.getOrPut("$family|$weight") {
        val base = HostServices.bundledTypeface(family)
            ?: android.graphics.Typeface.create(family, android.graphics.Typeface.NORMAL)
        FontFamily(HostServices.weighted(base, weight))
    }
    return when {
        params?.str("mono") == "1" -> FontFamily.Monospace
        params?.str("design") == "serif" -> FontFamily.Serif
        else -> null
    }
}

/** A list row's padding: `.listRowInsets` ("top,leading,bottom,trailing",
 *  "-" for a side left to the list), each side the list's otherwise. */
private fun rowInsetsPadding(params: Params, vertical: Float, horizontal: Float): PaddingValues {
    val parts = params.str("rowInsets").split(",")
    fun side(i: Int, standard: Float) = if (parts.size == 4) parts[i].toFloatOrNull() ?: standard else standard
    // In an outline: a level further in for each group around it.
    val indent = 20f * (params.str("level").toFloatOrNull() ?: 0f)
    return PaddingValues(start = (side(1, horizontal) + indent).dp, top = side(0, vertical).dp, end = side(3, horizontal).dp, bottom = side(2, vertical).dp)
}

/** Where a grouped list's row sits in its group: its corners. */
internal data class RowPlace(val first: Boolean, val last: Boolean)

/** The row being drawn's place in its group, in a grouped list (null in a
 *  plain one, or outside a list). */
private val LocalRowPlace = compositionLocalOf<RowPlace?> { null }

/** Whether the list being drawn is a sidebar (`.listStyle(.sidebar)`). */
private val LocalSidebarList = compositionLocalOf { false }

/** A sidebar's row, as a navigation drawer's item is: on the list's ground,
 *  no lines between rows; selected, a system-blue rounded fill 12dp in from
 *  the sides, its text white. */
@Composable
private fun SidebarListRow(n: UNode, m: Modifier, params: Params, bw: Boolean, bh: Boolean) {
    val selected = params.str("selected") == "1" && params.str("rowOwnBg") != "1"
    val blue = if (isSystemInDarkTheme()) Color(0xFF0091FF) else Color(0xFF0088FF)
    val padding = rowInsetsPadding(params, 10f, 16f)
    Box(
        m.fillMaxWidth()
            .padding(horizontal = 12.dp, vertical = 1.dp)
            .clip(RoundedCornerShape(16.dp))
            .then(if (selected) Modifier.background(blue) else Modifier)
    ) {
        // A swipe row slides on the sidebar's own ground (or the selection's
        // blue): Material's surface stood in a lighter box on it.
        CompositionLocalProvider(
            LocalRowContainer provides (if (selected) blue else pageGround()),
            LocalContentColor provides (if (selected) Color.White else LocalContentColor.current),
            LocalOnSelection provides selected,
        ) {
            Box(
                Modifier.fillMaxWidth().defaultMinSize(minHeight = LocalListMinRowHeight.current.dp).padding(padding),
                contentAlignment = Alignment.CenterStart,
            ) {
                for ((i, c) in n.children.withIndex()) key(childKey(c, i)) { IsoNode(c, boxChildModifier(c), bw, bh) }
            }
        }
    }
}

/** Whether what is drawn sits on a selected row's system-blue fill. */
private val LocalOnSelection = compositionLocalOf { false }

/** A colour as it reads on a selected row: white, at the colour's own
 *  opacity (a secondary line stays the lighter one, as iOS draws the text of
 *  a selected cell). The guest resolved it before the row was selected. */
@Composable
private fun onSelection(color: Color): Color =
    if (LocalOnSelection.current) Color.White.copy(alpha = color.alpha) else color

/** The ground of the row being drawn (what a swipe row's content slides on). */
private val LocalRowContainer = compositionLocalOf { Color.Unspecified }

/** The row's padding, taken by a swipe row's sliding content instead of the
 *  cell (so the whole cell slides). */
private val LocalSwipePadding = compositionLocalOf { PaddingValues(0.dp) }

/** Whether a list's style is a grouped one: anything but plain and the
 *  sidebar's (SwiftUI's automatic style on a phone is inset grouped). */
internal fun isGroupedList(params: Params?): Boolean {
    val style = params?.str("listStyle") ?: ""
    return style != "plain" && style != "sidebar"
}

/** Each row's place in its group: headers (a section's start) and footers
 *  (its end) end one. */
private fun groupPlaces(rows: List<UNode>): List<RowPlace?> {
    fun cell(c: UNode) = c.attrs.params.str("cell") ?: ""
    fun bounds(c: UNode) = cell(c).let { it == "header" || it == "footer" }
    val out = ArrayList<RowPlace?>(rows.size)
    for (i in rows.indices) {
        if (bounds(rows[i])) {
            out.add(RowPlace(first = i == 0, last = false))
            continue
        }
        val first = i == 0 || bounds(rows[i - 1])
        val last = i == rows.size - 1 || bounds(rows[i + 1])
        out.add(RowPlace(first, last))
    }
    return out
}

/** The ground a pane shows behind its content: a backdrop the content
 *  draws, a grouped list's container tone, else the page's. */
@Composable
internal fun paneGround(node: UNode?): Color {
    backdropColor(node)?.let { return it }
    val content = if (node?.attrs?.kind == "hostView" && node.attrs.view == "navstack")
        contentChildren(node).firstOrNull() else node
    val p = edgeScroll(content)?.attrs?.params
    if (p?.str("list") == "1" && isGroupedList(p)) return groupedGround()
    return MaterialTheme.colorScheme.background
}

/** What a grouped list sits on: Material's container tone under its rows. */
@Composable
internal fun groupedGround(): Color = MaterialTheme.colorScheme.surfaceContainer

/** A grouped list's row: a segment of its group. */
@Composable
internal fun groupedRowContainer(): Color =
    if (isSystemInDarkTheme()) MaterialTheme.colorScheme.surfaceContainerHigh else MaterialTheme.colorScheme.surfaceContainerLowest

@Composable
private fun GroupedRow(n: UNode, m: Modifier, params: Params, place: RowPlace, bw: Boolean, bh: Boolean) {
    // A row with a view behind it (`.listRowBackground(view)`) draws its
    // own ground and selection: the segment is its shape alone.
    val ownBg = params.str("rowOwnBg") == "1"
    val selected = params.str("selected") == "1" && !ownBg
    val outer = 20.dp
    val inner = 4.dp
    val shape = RoundedCornerShape(
        topStart = if (place.first) outer else inner, topEnd = if (place.first) outer else inner,
        bottomStart = if (place.last) outer else inner, bottomEnd = if (place.last) outer else inner,
    )
    // `.listRowBackground`, or the selection, or the segment's tone.
    val rowBg = params.str("rowBg").takeIf { it.isNotEmpty() }?.let { hex ->
        runCatching { Color(android.graphics.Color.parseColor(if (hex.startsWith("#")) hex else "#$hex")) }.getOrNull()
    }
    // Selected: the system blue, its text white (the selected row just
    // changes its background colour to the system blue).
    val container = when {
        ownBg -> Color.Transparent
        selected -> if (isSystemInDarkTheme()) Color(0xFF0091FF) else Color(0xFF0088FF)
        rowBg != null -> rowBg
        else -> groupedRowContainer()
    }
    // Material's list item metrics, unless the app set its own
    // (`.listRowInsets`).
    val rowPadding = rowInsetsPadding(params, 12f, 16f)
    // A swipe row slides the whole segment: it takes the padding.
    val swipes = n.children.singleOrNull()?.attrs?.params?.str("swipe")?.isNotEmpty() == true
    Box(
        m.fillMaxWidth()
            .padding(start = 16.dp, end = 16.dp, bottom = if (place.last) 0.dp else 2.dp)
            .clip(shape)
            .background(container)
    ) {
        CompositionLocalProvider(
            LocalRowContainer provides container,
            LocalSwipePadding provides (if (swipes) rowPadding else PaddingValues(0.dp)),
            LocalContentColor provides (if (selected) Color.White else LocalContentColor.current),
            LocalOnSelection provides selected,
        ) {
            // The row's own background (`.listRowBackground(view)`) fills the
            // segment, padding and all; the content sits in the padding.
            fun layer(c: UNode) = c.attrs.params.str("layer") ?: ""
            Box(Modifier.fillMaxWidth()) {
                for (c in n.children) if (layer(c) == "background") IsoLayer(c, bw, bh)
                Box(
                    Modifier.fillMaxWidth()
                        .defaultMinSize(minHeight = LocalListMinRowHeight.current.dp)
                        .then(if (swipes) Modifier else Modifier.padding(rowPadding)),
                    contentAlignment = Alignment.CenterStart,
                ) {
                    for ((i, c) in n.children.withIndex()) if (layer(c).isEmpty()) key(childKey(c, i)) {
                        IsoNode(c, if (swipes) Modifier.fillMaxWidth() else boxChildModifier(c), bw, bh)
                    }
                }
                for (c in n.children) if (layer(c) == "overlay") IsoLayer(c, bw, bh)
            }
        }
    }
}

/** Whether the list being drawn shows lines between its rows (the list's
 *  `separators` param; rows can still hide their own). */
private val LocalListSeparators = compositionLocalOf { true }

/** The least a row of the list being drawn is tall: the platform's 44, or
 *  the list's `\.defaultMinListRowHeight` (its `minRowHeight` param). */
private val LocalListMinRowHeight = compositionLocalOf { 44f }

/** Whether `.id(target)` names the row itself: on its node or the wrappers
 *  just inside it. */
private fun isScrollTarget(row: UNode, target: String): Boolean {
    var node: UNode? = row
    repeat(5) {
        val n = node ?: return false
        if (n.attrs.params.str("vid") == target) return true
        node = n.children.singleOrNull()
    }
    return false
}

/** Whether the subtree holds the view `.id(target)` names. */
private fun holdsScrollTarget(n: UNode, target: String): Boolean {
    if (n.attrs.params.str("vid") == target) return true
    return n.children.any { holdsScrollTarget(it, target) }
}

/** The tree's root: the app's content, and any presentations over it.
 *  With a sheet or alert up the guest wraps the content in a layer stack
 *  beside them; the content is drawn from the same place either way, so it
 *  keeps its state (the pane a compact split shows, a list's scroll) while
 *  something is presented over it. Presentations draw in their own windows. */
// Safe areas and chrome insets (docs/renderer_layers.md, "bars"), as on the
// web: the app draws edge to edge; chrome at an edge (a navigation stack's
// bar, a `.safeAreaInset` bar) takes that edge's safe area (the status bar;
// the navigation bar or keyboard) and pins over the content; the screen's
// outermost vertical scroll flows beneath it, taking the chrome as its
// content padding, so it still scrolls fully to its first and last rows.

internal data class EdgeInsets(val top: Dp = 0.dp, val bottom: Dp = 0.dp)

/** The device's safe area not yet taken by chrome. */
internal val LocalSafeArea = compositionLocalOf { EdgeInsets() }

/** Chrome pinned over the content, for the screen's edge scroll to inset by. */
internal val LocalChrome = compositionLocalOf { EdgeInsets() }

/** The scroll that takes `LocalChrome` (compared by identity). */
internal val LocalEdgeScroll = compositionLocalOf<UNode?> { null }

private fun contentChildren(n: UNode): List<UNode> {
    // (A navigation stack's levels kept hidden are no content of it.)
    val children = if (n.attrs.kind == "hostView" && n.attrs.view == "navstack") shownNavChildren(n) else n.children
    return children.filter { (it.attrs.params.str("layer") ?: "").isEmpty() }
}

/** The fill of the backdrop the content paints behind itself (a Form's
 *  grouped ground: a full-bleed shape under the scroll in a ZStack), found
 *  through plain wrappers and a navigation stack; null when it paints none. */
internal fun backdropColor(start: UNode?): Color? {
    var node = start
    repeat(32) {
        val n = node ?: return null
        val j = n.attrs
        val ch = contentChildren(n)
        when {
            j.kind == "hostView" && j.view == "navstack" -> node = ch.firstOrNull()
            j.kind == "stack" && j.axis == "z" -> {
                val first = ch.firstOrNull() ?: return null
                if (first.attrs.kind != "shape" || !first.attrs.expandH) return null
                return colorOf(first.attrs, "fill")
            }
            (j.kind == "box" || (j.kind == "stack" && j.axis == "v")) && ch.size == 1 -> node = ch[0]
            else -> return null
        }
    }
    return null
}

/** The outermost vertical scroll the content reaches through plain wrappers
 *  (boxes, single-child columns, a backdrop's ZStack, an inset stack's
 *  content side), or null when the content is not a scroll. */
internal fun edgeScroll(start: UNode?): UNode? {
    var node = start
    // Deep enough for a screen's modifiers: at ten wrappers, Visor 0.29's
    // thread (an overlay more) was not found, and its bar lost the colour
    // it takes with content under it.
    repeat(32) {
        val n = node ?: return null
        val j = n.attrs
        val kind = j.kind
        if (kind == "scroll") return if (j.axis == "h") null else n
        val inset = j.params.str("inset") ?: ""
        val ch = contentChildren(n)
        node = when {
            kind == "stack" && inset.isNotEmpty() && ch.size == 2 -> ch[if (inset == "top") 1 else 0]
            kind == "stack" && j.axis == "z" -> ch.filter { it.attrs.kind != "shape" && it.attrs.kind != "gradient" }.singleOrNull() ?: return null
            (kind == "box" || (kind == "stack" && j.axis == "v")) && ch.size == 1 -> ch[0]
            else -> return null
        }
    }
    return null
}

/** Whether the content has chrome (or an edge scroll) that takes the safe
 *  area at the top or the bottom edge; the screen pads the edges it doesn't. */
private fun takesEdge(n: UNode?, top: Boolean): Boolean {
    n ?: return false
    val j = n.attrs
    val kind = j.kind
    val view = j.view
    val inset = j.params.str("inset") ?: ""
    val ch = contentChildren(n)
    return when {
        kind == "hostView" && view == "navstack" ->
            top || takesEdge(if (j.params.str("principalContent") == "1") ch.firstOrNull() else ch.singleOrNull(), false)
        kind == "hostView" && view == "navsplit" -> ch.isNotEmpty() && ch.all { takesEdge(it, top) }
        kind == "hostView" && view == "tabs" -> !top || (ch.isNotEmpty() && ch.all { takesEdge(it, true) })
        kind == "scroll" -> !top && j.axis != "h"
        kind == "stack" && inset.isNotEmpty() && ch.size == 2 ->
            if ((inset == "top") == top) true else takesEdge(ch[if (inset == "top") 1 else 0], top)
        kind == "stack" && j.axis == "z" ->
            takesEdge(ch.filter { it.attrs.kind != "shape" && it.attrs.kind != "gradient" }.singleOrNull(), top)
        (kind == "box" || (kind == "stack" && j.axis == "v")) && ch.size == 1 -> takesEdge(ch[0], top)
        else -> false
    }
}

/** A screen's content, edge to edge: the safe area goes to the chrome that
 *  takes it, and the screen pads the edges nothing takes. Its sides keep
 *  clear of a navigation bar beside the screen (three-button navigation in
 *  landscape) and of a display cutout there, as SwiftUI's safe area keeps
 *  content from a phone's sides in landscape; the page's ground runs on
 *  under them. */
@Composable
internal fun SafeAreaScreen(content: UNode, body: @Composable () -> Unit) {
    val density = LocalDensity.current
    val direction = LocalLayoutDirection.current
    val status = with(density) { WindowInsets.statusBars.getTop(density).toDp() }
    val bottom = with(density) { maxOf(WindowInsets.navigationBars.getBottom(density), WindowInsets.ime.getBottom(density)).toDp() }
    val sides = WindowInsets.navigationBars.union(WindowInsets.displayCutout)
    val left = with(density) { sides.getLeft(density, direction).toDp() }
    val right = with(density) { sides.getRight(density, direction).toDp() }
    val top = takesEdge(content, true)
    val below = takesEdge(content, false)
    // A root smaller than the screen sits in its middle, as SwiftUI centres
    // a window's content (a VStack of a label and a button, say).
    Box(Modifier.fillMaxSize().background(pageGround()).absolutePadding(left = left, right = right)
        .padding(top = if (top) 0.dp else status, bottom = if (below) 0.dp else bottom),
        contentAlignment = Alignment.Center) {
        CompositionLocalProvider(
            LocalSafeArea provides EdgeInsets(if (top) status else 0.dp, if (below) bottom else 0.dp),
            // The edges padded here are what a view ignoring the safe area
            // reaches back into.
            LocalSafeExtension provides SafeExtension(if (top) 0.dp else status, if (below) 0.dp else bottom),
        ) {
            body()
        }
    }
}

/** `.safeAreaInset(edge:)`: the bar pinned at that edge over the content,
 *  in the edge's safe area (on the keyboard when it is up); the content's
 *  edge scroll takes the bar's height as its inset. */
@Composable
private fun IsoInsetStack(n: UNode, m: Modifier, bw: Boolean, bh: Boolean) {
    // A screen's `.bottomBar` toolbar (iOS 26's floating bar of a search
    // field and a button) in Material's shapes, when it is only those.
    if (MaterialBottomBar(n, m, bw, bh)) return
    val atTop = n.attrs.params.str("inset") == "top"
    val main = n.children[if (atTop) 1 else 0]
    val bar = n.children[if (atTop) 0 else 1]
    val safe = LocalSafeArea.current
    val chrome = LocalChrome.current
    val density = LocalDensity.current
    val target = edgeScroll(main)
    // Over a scroll the bar (a composer) is on the page's ground, opaque:
    // the rows pass under it out of sight, as under a Material bottom bar.
    val ground = backdropColor(main) ?: pageGround()
    // The bar is measured first and the content composed with its height in
    // the same pass (as Scaffold does): a height learned after the frame
    // (onSizeChanged) reached the content's inset a frame late, and a thread
    // opened with its last rows under the composer for that frame.
    SubcomposeLayout(m) { constraints ->
        val barPlaceables = subcompose("bar") {
            Box(
                // As tall as its content (measured without the screen's
                // height, which a greedy view in it would otherwise take whole).
                Modifier.fillMaxWidth()
                    .wrapContentHeight(unbounded = true)
                    .then(if (target != null) Modifier.background(ground) else Modifier)
                    .padding(top = if (atTop) safe.top else 0.dp, bottom = if (atTop) 0.dp else safe.bottom)
            ) {
                // (Only a scroll passes under the bar: see IsoNavStack.)
                CompositionLocalProvider(LocalSafeArea provides EdgeInsets(), LocalChrome provides EdgeInsets(), LocalEdgeScroll provides null) {
                    IsoNode(bar, Modifier.fillMaxWidth(), bw, false)
                }
            }
        }.map { it.measure(constraints.copy(minWidth = 0, minHeight = 0)) }
        val barPx = barPlaceables.maxOfOrNull { it.height } ?: 0
        val barHeight = with(density) { barPx.toDp() }
        val inner = if (atTop) EdgeInsets(barHeight, chrome.bottom) else EdgeInsets(chrome.top, barHeight)
        val mainPlaceables = subcompose("main") {
            CompositionLocalProvider(
                LocalSafeArea provides (if (atTop) safe.copy(top = 0.dp) else safe.copy(bottom = 0.dp)),
                LocalChrome provides (if (target != null) inner else EdgeInsets()),
                LocalEdgeScroll provides target,
            ) {
                Box(Modifier.fillMaxSize()
                    .then(if (target != null) Modifier else Modifier.padding(top = inner.top, bottom = inner.bottom))) {
                    IsoNode(main, Modifier.fillMaxSize(), bw, bh)
                }
            }
        }.map { it.measure(constraints) }
        val width = maxOf(constraints.minWidth, mainPlaceables.maxOfOrNull { it.width } ?: 0)
        val height = maxOf(constraints.minHeight, mainPlaceables.maxOfOrNull { it.height } ?: 0)
        layout(width, height) {
            mainPlaceables.forEach { it.place(0, 0) }
            // Over the content, at its edge.
            barPlaceables.forEach { it.place((width - it.width) / 2, if (atTop) 0 else height - it.height) }
        }
    }
}

/** A `.bottomBar` toolbar that is a search field and a button (with spacers)
 *  as Android draws them: the field a Material search bar at the top of the
 *  screen, under its title; the button a floating action button at the
 *  bottom end, with its label when it has one (Gmail's Compose). Anything
 *  else in the bar keeps iOS's row (false). */
@Composable
private fun MaterialBottomBar(n: UNode, m: Modifier, bw: Boolean, bh: Boolean): Boolean {
    val events = LocalIsoEvents.current
    val params = n.attrs.params
    val kinds = params.str("bottomBar").takeIf { it.isNotEmpty() }?.split("\n") ?: return false
    if (params.str("inset") != "bottom" || n.children.size != 2) return false
    if (kinds.any { it !in setOf("search", "button", "fixed", "flex") }) return false
    if (kinds.count { it == "search" } > 1 || kinds.count { it == "button" } > 1) return false
    // The row's views, in the kinds' order (a fixed spacer has none).
    val row = n.children[1].children.singleOrNull() ?: return false
    var next = 0
    var searchNode: UNode? = null
    var buttonNode: UNode? = null
    for (kind in kinds) {
        if (kind == "fixed") continue
        val view = row.children.getOrNull(next++) ?: return false
        if (kind == "search") searchNode = view
        if (kind == "button") buttonNode = view
    }
    val field = searchNode?.let { findKind(it, "textField") }
    if (searchNode != null && field == null) return false
    val tap = buttonNode?.let { findTap(it) }
    if (buttonNode != null && tap == null) return false
    val main = n.children[0]
    val safe = LocalSafeArea.current
    val chrome = LocalChrome.current
    val target = edgeScroll(main)
    // The content clears the button: its scroll runs on under it.
    val fabRoom = if (tap != null) 88.dp else 0.dp
    Box(m.fillMaxSize()) {
        Column(Modifier.fillMaxSize()) {
            if (field != null) MaterialSearchBar(field, Modifier.padding(start = 16.dp, end = 16.dp, top = 4.dp, bottom = 12.dp))
            Box(Modifier.weight(1f).fillMaxWidth()) {
                val inner = EdgeInsets(chrome.top, safe.bottom + fabRoom)
                CompositionLocalProvider(
                    LocalSafeArea provides safe.copy(bottom = 0.dp),
                    LocalChrome provides (if (target != null) inner else EdgeInsets()),
                    LocalEdgeScroll provides target,
                ) {
                    Box(Modifier.fillMaxSize().then(if (target != null) Modifier else Modifier.padding(bottom = inner.bottom))) {
                        IsoNode(main, Modifier.fillMaxSize(), bw, bh)
                    }
                }
            }
        }
        if (tap != null && buttonNode != null) {
            val symbol = findSymbol(buttonNode)
            val label = findLabel(buttonNode)
            val icon: @Composable () -> Unit = {
                Symbols.named(symbol)?.let { Icon(symbolVector(it), contentDescription = if (label.isEmpty()) null else label, modifier = Modifier.size(24.dp)) }
            }
            val place = Modifier.align(Alignment.BottomEnd).padding(end = 16.dp, bottom = 16.dp + safe.bottom)
            if (label.isNotEmpty()) {
                ExtendedFloatingActionButton(onClick = { events.send(tap, "") }, modifier = place, icon = icon, text = { Text(label) })
            } else {
                FloatingActionButton(onClick = { events.send(tap, "") }, modifier = place) { icon() }
            }
        }
    }
    return true
}

/** Material's search bar (a full-width pill in the high container tone)
 *  around the guest's search field. */
@Composable
private fun MaterialSearchBar(field: UNode, modifier: Modifier) {
    val events = LocalIsoEvents.current
    val j = field.attrs
    val value = j.vText
    Row(
        modifier.fillMaxWidth().height(56.dp).clip(RoundedCornerShape(28.dp))
            .background(MaterialTheme.colorScheme.surfaceContainerHigh)
            .padding(start = 16.dp, end = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(Icons.Filled.Search, contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
        Spacer(Modifier.width(12.dp))
        Box(Modifier.weight(1f)) {
            CompositionLocalProvider(LocalContentColor provides MaterialTheme.colorScheme.onSurface) {
                IsoTextField(
                    id = j.id, value = value, placeholder = j.placeholder,
                    editID = j.edit, search = true, modifier = Modifier, plain = true,
                    focusID = j.params.str("focusId") ?: "",
                    focusWanted = j.params.str("focus") == "1",
                    submitID = j.params.str("submit") ?: "",
                )
            }
        }
        if (value.isNotEmpty()) {
            IconButton(onClick = { events.send(j.edit, "") }) {
                Icon(Icons.Filled.Close, contentDescription = "Clear the search", tint = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        } else {
            Spacer(Modifier.width(12.dp))
        }
    }
}

/** The first node of a kind in a subtree. */
private fun findKind(n: UNode, kind: String): UNode? {
    if (n.attrs.kind == kind) return n
    for (c in n.children) findKind(c, kind)?.let { return it }
    return null
}

/** The first tap action in a subtree (a button's). */
private fun findTap(n: UNode): String? {
    n.attrs.tap.takeIf { it.isNotEmpty() }?.let { return it }
    for (c in n.children) findTap(c)?.let { return it }
    return null
}

/** The first symbol a subtree draws (an icon button's glyph). */
private fun findSymbol(n: UNode): String {
    n.attrs.params.str("symbol")?.takeIf { it.isNotEmpty() }?.let { return it }
    for (c in n.children) findSymbol(c).takeIf { it.isNotEmpty() }?.let { return it }
    return ""
}

/** What a subtree is called (its accessibility label: an icon-only
 *  Label's title). */
private fun findLabel(n: UNode): String {
    val p = n.attrs.params
    if (p != null && p.has("a11yLabel")) return p.str("a11yLabel")
    for (c in n.children) findLabel(c).takeIf { it.isNotEmpty() }?.let { return it }
    return ""
}

/** Draws a tree, its node events going to [events]: the app's own by
 *  default, or those of a tree of its own (an [IsoTreeState]'s). */
@Composable
fun IsoRoot(root: UNode, events: IsoEvents = LocalIsoEvents.current) {
    androidx.compose.runtime.CompositionLocalProvider(LocalIsoEvents provides events) { IsoRootContent(root) }
}

@Composable
private fun IsoRootContent(root: UNode) {
    val presented = root.attrs.kind == "stack" && root.attrs.axis == "z" &&
        root.children.size > 1 && root.children.drop(1).all { it.attrs.kind == "presentation" }
    val content = if (presented) root.children[0] else root
    SafeAreaScreen(content) { IsoNode(content, Modifier, boundedH = true) }
    if (presented) {
        for ((i, p) in root.children.drop(1).withIndex()) key(childKey(p, i + 1)) { IsoNode(p, Modifier, boundedH = true) }
    }
}

/** `pointerInput` that also takes a pointer outside this node's bounds when
 *  it lands on a descendant drawn there (moved or zoomed by `.offset` /
 *  `.scaleEffect`), as SwiftUI's gestures do. Compose skips an ancestor's
 *  pointer handler out of its bounds unless the node intercepts. */
private fun Modifier.pointerInputOverChildren(key: String, handler: suspend PointerInputScope.() -> Unit): Modifier =
    this then OverChildrenPointerElement(key, handler)

private class OverChildrenPointerElement(
    val key: String,
    val handler: suspend PointerInputScope.() -> Unit,
) : ModifierNodeElement<OverChildrenPointerNode>() {
    override fun create() = OverChildrenPointerNode(handler)
    // Compose deprecates this setter (at ERROR level in 1.12) for
    // `pointerInputEventHandler`, which Compose 1.7, the oldest an app may
    // build the runtime against (README), doesn't have. The setter is still
    // there and still restarts the handler, so a host on a later Compose
    // compiles it with the deprecation suppressed and runs it as before.
    @Suppress("DEPRECATION", "DEPRECATION_ERROR")
    override fun update(node: OverChildrenPointerNode) { node.inner.pointerInputHandler = handler }
    // Handlers only name ids, so the key alone decides a restart.
    override fun equals(other: Any?) = other is OverChildrenPointerElement && other.key == key
    override fun hashCode() = key.hashCode()
}

private class OverChildrenPointerNode(handler: suspend PointerInputScope.() -> Unit) : DelegatingNode(), PointerInputModifierNode {
    val inner = delegate(SuspendingPointerInputModifierNode(handler))
    override fun onPointerEvent(pointerEvent: PointerEvent, pass: PointerEventPass, bounds: IntSize) =
        inner.onPointerEvent(pointerEvent, pass, bounds)
    override fun onCancelPointerInput() = inner.onCancelPointerInput()
    override fun interceptOutOfBoundsChildEvents() = true
}

/** `onTapGesture(count: 2)`: two taps close in time and place. Unlike
 *  detectTapGestures it keeps a pointer outside the node's own bounds, so a
 *  view drawn moved or zoomed inside it (`.offset`/`.scaleEffect`) takes the
 *  taps wherever it is drawn, as SwiftUI hit-tests it. A tap that turns into
 *  a drag or pinch (consumed by guestGestures) doesn't count. */
/** A plain button's press: no ripple, the whole label at [PLAIN_PRESSED_ALPHA]
 *  while a finger is down. */
private fun Modifier.plainPress(id: String, events: IsoEvents): Modifier = composed {
    val source = remember { androidx.compose.foundation.interaction.MutableInteractionSource() }
    val pressed by source.collectIsPressedAsState()
    this
        .graphicsLayer { alpha = if (pressed) PLAIN_PRESSED_ALPHA else 1f }
        .clickable(interactionSource = source, indication = null) { events.send(id, "") }
}

/** A tap anywhere in the view, its ripple inside `shape`. */
private fun Modifier.clippedPress(id: String, events: IsoEvents, shape: androidx.compose.ui.graphics.Shape): Modifier = composed {
    val source = remember { androidx.compose.foundation.interaction.MutableInteractionSource() }
    this.clickable(interactionSource = source, indication = null) { events.send(id, "") }
        .clip(shape)
        .indication(source, androidx.compose.foundation.LocalIndication.current)
}

/** A button whose style shows its press itself: told of it ("1" down, "0" let
 *  go or taken by a scroll), with no ripple. */
private fun Modifier.reportedPress(id: String, press: String, events: IsoEvents): Modifier = composed {
    val source = remember { androidx.compose.foundation.interaction.MutableInteractionSource() }
    ReportPress(source, press, events)
    this.clickable(interactionSource = source, indication = null) { events.send(id, "") }
}

@Composable
private fun ReportPress(source: androidx.compose.foundation.interaction.InteractionSource, press: String, events: IsoEvents) {
    val id by rememberUpdatedState(press)
    LaunchedEffect(source) {
        source.interactions.collect {
            when (it) {
                is androidx.compose.foundation.interaction.PressInteraction.Press -> events.send(id, "1")
                is androidx.compose.foundation.interaction.PressInteraction.Release,
                is androidx.compose.foundation.interaction.PressInteraction.Cancel -> events.send(id, "0")
            }
        }
    }
}

/** How far a pressed plain button's label fades. */
private const val PLAIN_PRESSED_ALPHA = 0.35f

/** A tap inside a `.contentShape` ("rr:<radius>", "capsule", "circle";
 *  N19): a press outside it isn't taken, and a pressed button shows
 *  Material's pressed state layer (the content colour at 10%) in the shape
 *  rather than a ripple across the view's rectangle; a plain one dims its
 *  label, as `plainPress`, and a style that shows its press is told of it
 *  (`press`, its handler). The label isn't clipped: SwiftUI's content shape
 *  changes where a tap lands, not what is drawn. */
private fun Modifier.shapedPress(id: String, events: IsoEvents, shape: String, plain: Boolean, press: String): Modifier = composed {
    val source = remember { androidx.compose.foundation.interaction.MutableInteractionSource() }
    if (press.isNotEmpty()) ReportPress(source, press, events)
    val pressed by source.collectIsPressedAsState()
    val layer by androidx.compose.animation.core.animateFloatAsState(if (pressed) 1f else 0f, label = "contentShapePress")
    val tint = LocalContentColor.current
    this
        .pointerInput(shape) {
            // Before the click sees it: a press outside the shape is
            // consumed here, so the click never starts.
            awaitEachGesture {
                val down = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
                if (!contentShapeContains(shape, size.width.toFloat(), size.height.toFloat(), down.position)) down.consume()
            }
        }
        .then(
            if (press.isNotEmpty()) {
                Modifier
            } else if (plain) {
                Modifier.graphicsLayer { alpha = if (pressed) PLAIN_PRESSED_ALPHA else 1f }
            } else {
                Modifier.drawWithContent {
                    drawContent()
                    if (layer > 0f) drawContentShape(shape, tint.copy(alpha = 0.10f * layer))
                }
            },
        )
        .clickable(interactionSource = source, indication = null) { events.send(id, "") }
}

/** The content shape's corner radius in pixels for a view `w` by `h`. */
private fun androidx.compose.ui.unit.Density.contentShapeRadius(shape: String, w: Float, h: Float): Float = when {
    shape == "capsule" || shape == "circle" -> minOf(w, h) / 2f
    shape.startsWith("rr:") -> (shape.removePrefix("rr:").toFloatOrNull() ?: 0f).dp.toPx().coerceAtMost(minOf(w, h) / 2f)
    else -> 0f
}

/** Whether `p` is inside the content shape. A circle is the largest that
 *  fits, centred, as SwiftUI's `Circle` in a frame that isn't square. */
private fun androidx.compose.ui.unit.Density.contentShapeContains(shape: String, w: Float, h: Float, p: Offset): Boolean {
    if (shape == "circle") {
        val r = minOf(w, h) / 2f
        return (p - Offset(w / 2f, h / 2f)).getDistance() <= r
    }
    val r = contentShapeRadius(shape, w, h)
    return androidx.compose.ui.geometry.RoundRect(0f, 0f, w, h, androidx.compose.ui.geometry.CornerRadius(r, r)).contains(p)
}

private fun androidx.compose.ui.graphics.drawscope.DrawScope.drawContentShape(shape: String, color: Color) {
    val w = size.width
    val h = size.height
    if (shape == "circle") {
        drawCircle(color, radius = minOf(w, h) / 2f, center = Offset(w / 2f, h / 2f))
    } else {
        val r = contentShapeRadius(shape, w, h)
        drawRoundRect(color, cornerRadius = androidx.compose.ui.geometry.CornerRadius(r, r))
    }
}

/** A view's place in the window, for gestures whose positions are its. */
private class ViewPlace {
    var coordinates: LayoutCoordinates? = null

    /** A point of the view, in points: its own, or the window's. */
    fun text(at: Offset, inWindow: Boolean, density: Float): String {
        val point = if (inWindow) coordinates?.takeIf { it.isAttached }?.localToWindow(at) ?: at else at
        return "${point.x / density},${point.y / density}"
    }
}

/** A tap that sends where it was, "x,y"; TalkBack's or a keyboard's sends
 *  nothing, having no place. */
private fun Modifier.placedTap(id: String, events: IsoEvents, inWindow: Boolean): Modifier = composed {
    val place = remember { ViewPlace() }
    val density = LocalDensity.current.density
    var last by remember { mutableStateOf<Offset?>(null) }
    onGloballyPositioned { place.coordinates = it }
        .pointerInput(id) {
            awaitEachGesture {
                last = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial).position
                while (true) {
                    val event = awaitPointerEvent(PointerEventPass.Initial)
                    last = event.changes[0].position
                    if (event.changes.none { it.pressed }) break
                }
            }
        }
        .clickable {
            events.send(id, last?.let { place.text(it, inWindow, density) } ?: "")
            last = null
        }
}

/** `space`: where the tap was is sent too, in the view or the window
 *  ("local", "global"); empty, nothing is. */
private fun Modifier.doubleTap(id: String, events: IsoEvents, space: String): Modifier = composed {
    val place = remember { ViewPlace() }
    onGloballyPositioned { place.coordinates = it }.doubleTap(id, events, space, place)
}

private fun Modifier.doubleTap(id: String, events: IsoEvents, space: String, place: ViewPlace): Modifier = pointerInputOverChildren("$id|$space") {
    suspend fun AwaitPointerEventScope.tapUp(down: PointerInputChange): Boolean {
        while (true) {
            val event = awaitPointerEvent()
            if (event.changes.any { it.isConsumed }) return false
            if ((event.changes[0].position - down.position).getDistance() > viewConfiguration.touchSlop) return false
            if (event.changes.none { it.pressed }) return true
        }
    }
    awaitEachGesture {
        val first = awaitFirstDown(requireUnconsumed = false)
        if (!tapUp(first)) return@awaitEachGesture
        val second = withTimeoutOrNull(viewConfiguration.doubleTapTimeoutMillis) {
            awaitFirstDown(requireUnconsumed = false)
        } ?: return@awaitEachGesture
        if ((second.position - first.position).getDistance() > viewConfiguration.touchSlop * 4) return@awaitEachGesture
        if (tapUp(second)) {
            events.send(id, if (space.isEmpty()) "" else place.text(second.position, space == "global", density))
        }
    }
}

/** Tracks a view's `.gesture`: once the fingers move past the touch slop
 *  (or pinch), the running translation (in points) goes to the drag handler
 *  and the magnification to the pinch handler, and "ended" to both when
 *  the last finger lifts. The gesture then owns the pointers (as a SwiftUI
 *  gesture does over a scroll view it sits in). */
/** A guest's long press, reported as the web's is (see the caller). */
private fun Modifier.guestLongPress(events: IsoEvents, id: String, minSeconds: Double, maxDistance: Float): Modifier =
    pointerInput(id, minSeconds, maxDistance) {
        awaitEachGesture {
            val down = awaitFirstDown(requireUnconsumed = false)
            events.send(id, "press:1")
            val limit = maxDistance * density
            // Within the time: lifted, or strayed (true); held: null.
            val endedEarly = withTimeoutOrNull((minSeconds * 1000).toLong()) {
                while (true) {
                    val change = awaitPointerEvent().changes.firstOrNull { it.id == down.id } ?: break
                    if (!change.pressed || (change.position - down.position).getDistance() > limit) break
                }
                true
            }
            if (endedEarly == null) {
                events.send(id, "fire")
                while (awaitPointerEvent().changes.any { it.pressed }) {}
            }
            events.send(id, "press:0")
        }
    }

private fun Modifier.guestGestures(
    events: IsoEvents, dragID: String, magnifyID: String, from: Boolean, inWindow: Boolean, atOnce: Boolean,
): Modifier =
    if (!from || !inWindow) guestGestures(events, dragID, magnifyID, from, inWindow, atOnce, ViewPlace())
    else composed {
        val place = remember { ViewPlace() }
        onGloballyPositioned { place.coordinates = it }
            .guestGestures(events, dragID, magnifyID, from, inWindow, atOnce, place)
    }

private fun Modifier.guestGestures(
    events: IsoEvents, dragID: String, magnifyID: String, from: Boolean, inWindow: Boolean, atOnce: Boolean, place: ViewPlace,
): Modifier = pointerInputOverChildren("$dragID|$magnifyID|$from|$inWindow|$atOnce") {
    awaitEachGesture {
        val down = awaitFirstDown(requireUnconsumed = false)
        val start = if (from) "," + place.text(down.position, inWindow, density) else ""
        val tracker = GuestGestureTracker(dragID, magnifyID, viewConfiguration.touchSlop, density, start) { id, value ->
            events.send(id, value)
        }
        if (atOnce) tracker.begin()
        try {
            while (true) {
                val event = awaitPointerEvent()
                // Taken away: Compose's cancellation (a synthetic release,
                // already consumed) or another handler consuming a move or
                // a release first (GuestGestureTracker).
                val takenAway = event.changes.any {
                    it.isConsumed && (it.changedToUpIgnoreConsumed() || it.positionChangedIgnoreConsumed())
                }
                val zoom = if (takenAway) 1f else event.calculateZoom()
                // calculatePan leaves out a lifted finger, and with it how far it
                // moved since the event before: a fast drag ended short of it.
                val lifted = event.changes.singleOrNull()?.takeIf { it.changedToUpIgnoreConsumed() }
                val pan = when {
                    takenAway -> Offset.Zero
                    lifted != null -> lifted.position - lifted.previousPosition
                    else -> event.calculatePan()
                }
                val goesOn = tracker.event(zoom, pan.x, pan.y, event.changes.any { it.pressed }, takenAway)
                if (tracker.active && !takenAway) event.changes.forEach { it.consume() }
                if (!goesOn) break
            }
        } finally {
            tracker.lost()
        }
    }
}
