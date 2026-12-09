package dev.isomer.metalprobe

// The Metal surface probe's screen, chosen by `--es layout`:
//   surface: one IsomerMetalSurfaceView, the whole screen;
//   mixed:   an IsomerView above an IsomerMetalSurfaceView, both drawing every frame
//            (of different heights, so the probe tells their windows apart);
//   two:     two IsomerViews, one above the other.
// `adb shell am broadcast -a dev.isomer.metalprobe.EXPECT --ei x <px> --ei y <px>`
// says where the next `input tap` lands (screen pixels): the probe compares
// it with what the surface's handler gets. `.REPORT` logs the counts.

import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Bundle
import android.view.View
import android.widget.LinearLayout
import dev.isomer.runtime.IsomerMetalSurfaceView
import dev.isomer.runtime.IsomerView
import dev.isomer.runtime.SwiftUIBridge

class MainActivity : Activity() {
    private val isomerViews = mutableListOf<IsomerView>()
    private val surfaces = mutableListOf<IsomerMetalSurfaceView>()
    private var receiver: BroadcastReceiver? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val column = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        val layout = intent.getStringExtra("layout") ?: "surface"
        val children: List<Pair<View, Float>> = when (layout) {
            "mixed" -> listOf(isomerView() to 2f, surfaceView() to 3f)
            "two" -> listOf(isomerView() to 1f, isomerView() to 1f)
            else -> listOf(surfaceView() to 1f)
        }
        for ((child, weight) in children) {
            column.addView(child, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, weight))
        }
        setContentView(column)
        for (surface in surfaces) SwiftUIBridge.probeStart(surface.surfaceID)

        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                when (intent.action) {
                    EXPECT -> expectTap(intent.getIntExtra("x", 0), intent.getIntExtra("y", 0))
                    REPORT -> SwiftUIBridge.probeReport()
                }
            }
        }
        val filter = IntentFilter().apply {
            addAction(EXPECT)
            addAction(REPORT)
        }
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(receiver, filter, Context.RECEIVER_EXPORTED)
        } else {
            registerReceiver(receiver, filter)
        }
        this.receiver = receiver
    }

    override fun onDestroy() {
        receiver?.let { unregisterReceiver(it) }
        super.onDestroy()
    }

    override fun onResume() {
        super.onResume()
        isomerViews.forEach { it.onResume() }
    }

    override fun onPause() {
        isomerViews.forEach { it.onPause() }
        super.onPause()
    }

    private fun isomerView() = IsomerView(this).also { isomerViews.add(it) }

    private fun surfaceView() = IsomerMetalSurfaceView(this).also { surfaces.add(it) }

    /** Screen pixels to the first surface's points, for the probe. */
    private fun expectTap(x: Int, y: Int) {
        val surface = surfaces.firstOrNull() ?: return
        val origin = IntArray(2)
        surface.getLocationOnScreen(origin)
        val density = resources.displayMetrics.density
        SwiftUIBridge.probeExpectTap(
            surface.surfaceID, ((x - origin[0]) / density).toDouble(), ((y - origin[1]) / density).toDouble(),
        )
    }

    private companion object {
        const val EXPECT = "dev.isomer.metalprobe.EXPECT"
        const val REPORT = "dev.isomer.metalprobe.REPORT"
    }
}
