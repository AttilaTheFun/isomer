package dev.isomer.bench.dragcards.native

// The drag repro in plain Jetpack Compose: a horizontally paged row of six
// cards, each a column of text, an icon, a shaped background and five
// buttons of a custom style, whose offset, scale and opacity follow one drag
// (the same screen as //drag_cards/isomer's DragCards.swift). The drag is a
// float state read only in graphicsLayer blocks, so a drag frame is a
// draw-phase change, as Compose animates.

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.wrapContentWidth
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlinx.coroutines.launch

private const val CARD_COUNT = 6
private const val CARD_WIDTH = 260f
private const val CARD_SPACING = 20f
private const val PITCH = CARD_WIDTH + CARD_SPACING

private val titles = listOf("Morning", "Weather", "Energy", "Alerts", "Clouds", "Night")
private val glyphs = listOf("☀", "☁", "⚡", "🔔", "★", "☾")
private val colors = listOf(
    Color(0.95f, 0.55f, 0.20f), Color(0.25f, 0.55f, 0.90f), Color(0.55f, 0.35f, 0.85f),
    Color(0.90f, 0.30f, 0.40f), Color(0.20f, 0.65f, 0.55f), Color(0.20f, 0.25f, 0.45f),
)

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent {
            MaterialTheme(colorScheme = lightColorScheme()) { DragCards() }
        }
    }
}

@Composable
private fun DragCards() {
    // The row's scroll position in dp (the page's, less the drag).
    val position = remember { Animatable(0f) }
    val scope = rememberCoroutineScope()
    Box(
        Modifier.fillMaxSize().background(Color(0.96f, 0.96f, 0.97f))
            .pointerInput(Unit) {
                var page = 0
                var start = 0f
                var dragged = 0f
                detectHorizontalDragGestures(
                    onDragStart = { start = position.value; dragged = 0f },
                    onHorizontalDrag = { change, amount ->
                        change.consume()
                        dragged += amount / density
                        scope.launch { position.snapTo(start - dragged) }
                    },
                    onDragEnd = {
                        page = (page - (dragged / PITCH).roundToInt()).coerceIn(0, CARD_COUNT - 1)
                        scope.launch { position.animateTo(page * PITCH, tween(250, easing = FastOutSlowInEasing)) }
                    },
                )
            },
        contentAlignment = Alignment.Center,
    ) {
        Row(
            Modifier.wrapContentWidth(unbounded = true)
                // The row's middle is the screen's: the page's card is brought there.
                .graphicsLayer { translationX = ((CARD_COUNT - 1) * PITCH / 2 - position.value) * density },
            horizontalArrangement = Arrangement.spacedBy(CARD_SPACING.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            for (index in 0 until CARD_COUNT) {
                Card(index, Modifier.graphicsLayer {
                    // 0 for the card in the middle, 1 for one a card away.
                    val distance = minOf(abs(index * PITCH - position.value) / PITCH, 1f)
                    scaleX = 1 - distance * 0.12f
                    scaleY = scaleX
                    alpha = 1 - distance * 0.45f
                })
            }
        }
    }
}

@Composable
private fun Card(index: Int, modifier: Modifier) {
    Column(
        modifier.width(CARD_WIDTH.dp).clip(RoundedCornerShape(22.dp)).background(colors[index]).padding(18.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(glyphs[index], fontSize = 28.sp, color = Color.White)
            Spacer(Modifier.weight(1f))
            Text("#${index + 1}", fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = Color.White.copy(alpha = 0.8f))
        }
        Text(titles[index], fontSize = 24.sp, fontWeight = FontWeight.Bold, color = Color.White)
        Text("A card of text, an icon and five buttons, all moved by one drag.", fontSize = 14.sp, color = Color.White.copy(alpha = 0.85f))
        for (button in 0 until 5) PillButton("Action ${button + 1}")
    }
}

/** The custom button style: a white capsule, its words black. */
@Composable
private fun PillButton(title: String) {
    Box(
        Modifier.fillMaxWidth().clip(CircleShape).background(Color.White.copy(alpha = 0.9f))
            .clickable {}.padding(vertical = 10.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(title, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = Color.Black)
    }
}
