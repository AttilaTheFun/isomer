package dev.isomer.scenekeepprobe

// The host of N18's step 0: two tabs, a native one and one whose Fragment
// shows the SwiftUI scene with Isomer(), switched with Fragment replace (the
// SwiftUI tab's view, and its composition, destroyed and made again). The
// host view "probeHost" counts how many times it has been made. Tabs A and
// B show scenes by key (N18, step 2: rememberIsomerScene), "detail" and
// "other"; "Forget A" ends A's, which starts anew when shown again.

import android.os.Bundle
import android.view.LayoutInflater
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import androidx.compose.ui.platform.ComposeView
import androidx.fragment.app.Fragment
import androidx.fragment.app.FragmentActivity
import dev.isomer.runtime.AppHostViews
import dev.isomer.runtime.KeptAndroidView
import dev.isomer.runtime.Isomer
import dev.isomer.runtime.IsomerRuntime
import dev.isomer.runtime.IsomerScenes
import dev.isomer.runtime.rememberIsomerScene

class MainActivity : FragmentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        IsomerRuntime.prepare(this)
        // An Android View, kept across the composition being made again
        // within this activity (AppHostViews.KeptAndroidView).
        AppHostViews.factories["probeHost"] = { _, modifier, edit ->
            AppHostViews.KeptAndroidView(edit, modifier, factory = { context ->
                TextView(context).apply { text = "host view made ${++hostViewsMade}" }
            })
        }
        // One id across the activity's recreations: the Fragment Android restores
        // after a rotation goes back into it.
        val content = FrameLayout(this).apply { id = CONTAINER }
        val bar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            addView(Button(this@MainActivity).apply {
                text = "Native tab"
                setOnClickListener { show(content.id, NativeTab()) }
            })
            addView(Button(this@MainActivity).apply {
                text = "SwiftUI tab"
                setOnClickListener { show(content.id, SwiftUITab()) }
            })
            addView(Button(this@MainActivity).apply {
                text = "A"
                setOnClickListener { show(content.id, KeyedTab.of("detail")) }
            })
            addView(Button(this@MainActivity).apply {
                text = "B"
                setOnClickListener { show(content.id, KeyedTab.of("other")) }
            })
            addView(Button(this@MainActivity).apply {
                text = "Forget A"
                setOnClickListener { IsomerScenes.forget("detail") }
            })
        }
        setContentView(LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            addView(bar)
            addView(content, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f))
        })
        if (savedInstanceState == null) show(content.id, SwiftUITab())
    }

    private fun show(container: Int, fragment: Fragment) {
        supportFragmentManager.beginTransaction().replace(container, fragment).commit()
    }

    companion object {
        var hostViewsMade = 0
        private const val CONTAINER = 0x0F000001
    }
}

class NativeTab : Fragment() {
    override fun onCreateView(inflater: LayoutInflater, container: ViewGroup?, savedInstanceState: Bundle?): View =
        TextView(requireContext()).apply { text = "native tab" }
}

class SwiftUITab : Fragment() {
    override fun onCreateView(inflater: LayoutInflater, container: ViewGroup?, savedInstanceState: Bundle?): View =
        ComposeView(requireContext()).apply { setContent { Isomer() } }
}

/** A tab showing the scene by its key (its argument, kept across a rotation). */
class KeyedTab : Fragment() {
    override fun onCreateView(inflater: LayoutInflater, container: ViewGroup?, savedInstanceState: Bundle?): View {
        val key = requireArguments().getString(KEY) ?: "detail"
        return ComposeView(requireContext()).apply { setContent { Isomer(scene = rememberIsomerScene(key)) } }
    }

    companion object {
        private const val KEY = "key"

        fun of(key: String) = KeyedTab().apply { arguments = Bundle().apply { putString(KEY, key) } }
    }
}
