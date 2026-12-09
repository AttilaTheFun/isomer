package dev.isomer.surfacehostprobe

// IsomerView (the self-drawing host) with an app host view that is a
// SurfaceView, filled with the colour its value names; a tap on it reports
// "tapped" to SwiftUI. The host views alive are logged as they come and go
// ("live host views: N"), and an intent with `cycle` removes the IsomerView
// and adds a new one: the count must not grow.

import android.app.Activity
import android.content.Intent
import android.graphics.Color
import android.os.Bundle
import android.util.Log
import android.widget.FrameLayout
import androidx.compose.runtime.DisposableEffect
import android.view.MotionEvent
import android.view.SurfaceHolder
import android.view.SurfaceView
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.viewinterop.AndroidView
import dev.isomer.runtime.AppHostViews
import dev.isomer.runtime.IsomerView
import dev.isomer.runtime.LocalIsoEvents

class MainActivity : Activity() {
    private lateinit var isomer: IsomerView
    private lateinit var container: FrameLayout

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        AppHostViews.factories["probeSurface"] = { node, modifier, edit ->
            val events = LocalIsoEvents.current
            DisposableEffect(Unit) {
                live += 1
                Log.i("SurfaceHostProbe", "live host views: $live")
                onDispose {
                    live -= 1
                    Log.i("SurfaceHostProbe", "live host views: $live")
                }
            }
            val colour = rememberUpdatedState(if (node.optString("v") == "blue") Color.rgb(10, 132, 255) else Color.RED)
            AndroidView(
                factory = { context ->
                    SurfaceView(context).apply {
                        holder.addCallback(object : SurfaceHolder.Callback {
                            override fun surfaceCreated(holder: SurfaceHolder) = fill(holder, colour.value)
                            override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) =
                                fill(holder, colour.value)
                            override fun surfaceDestroyed(holder: SurfaceHolder) {}
                        })
                        setOnTouchListener { _, event ->
                            if (event.actionMasked == MotionEvent.ACTION_UP) AppHostViews.report(edit, "tapped", events)
                            true
                        }
                    }
                },
                modifier = modifier,
            )
        }
        container = FrameLayout(this)
        isomer = IsomerView(this)
        container.addView(isomer)
        setContentView(container)
    }

    /** `cycle`: this IsomerView removed and a new one added. */
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (!intent.getBooleanExtra("cycle", false)) return
        isomer.onPause()
        container.removeView(isomer)
        isomer = IsomerView(this)
        container.addView(isomer)
        isomer.onResume()
        Log.i("SurfaceHostProbe", "cycled")
    }

    companion object {
        var live = 0
    }

    private fun fill(holder: SurfaceHolder, colour: Int) {
        val canvas = holder.lockCanvas() ?: return
        canvas.drawColor(colour)
        holder.unlockCanvasAndPost(canvas)
    }

    override fun onResume() {
        super.onResume()
        isomer.onResume()
    }

    override fun onPause() {
        isomer.onPause()
        super.onPause()
    }
}
