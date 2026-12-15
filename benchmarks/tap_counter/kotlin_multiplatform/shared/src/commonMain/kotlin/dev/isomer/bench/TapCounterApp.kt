// The tap counter, Kotlin Multiplatform's (Compose Multiplatform): a "Tap me"
// button and a label counting taps, the same in every framework's app
// (benchmarks/README.md). It tells the native bench host when its first
// content is up and when each new count is.

package dev.isomer.bench

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

@Composable
fun TapCounterApp(bench: Bench) {
    var count by remember { mutableIntStateOf(0) }
    LaunchedEffect(Unit) { bench.contentReady() }
    MaterialTheme {
        Box(Modifier.fillMaxSize().background(Color.White), contentAlignment = Alignment.Center) {
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
                Text(
                    "Tapped $count time${if (count == 1) "" else "s"}",
                    fontSize = 20.sp,
                    color = Color.Gray,
                    modifier = Modifier.testTag("count"),
                )
                Spacer(Modifier.height(24.dp))
                Button(
                    onClick = {
                        count += 1
                        bench.changed("tap")
                    },
                    colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF5957D6)),
                    shape = RoundedCornerShape(10.dp),
                    contentPadding = PaddingValues(horizontal = 28.dp, vertical = 12.dp),
                    modifier = Modifier.testTag("tap"),
                ) {
                    Text("Tap me", fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
                }
            }
        }
    }
}
