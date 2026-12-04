package app.lelvo.android.brand

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.size
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.lelvo.android.ui.theme.LelvoMark

/** The mark at rest, for the end of Settings (iOS `SettingsFooter`). Same colours as [CatchingMark] in each theme. */
@Composable
fun StaticMark(width: Dp = 56.dp, modifier: Modifier = Modifier) {
    val path = remember { markPath() }
    val dark = MaterialTheme.colorScheme.background.luminance() < 0.5f
    val colors = if (dark) listOf(Color(0xFF8B5CFF), Color(0xFFC4B0FF)) else listOf(Color(0xFF5200FF), Color(0xFF2A1A41))
    Canvas(modifier.size(width, width / LelvoMark.ASPECT_RATIO)) {
        val k = size.width / LelvoMark.WIDTH
        val brush = Brush.linearGradient(colors, start = Offset(0f, LelvoMark.HEIGHT), end = Offset(LelvoMark.WIDTH, 0f))
        scale(k, k, pivot = Offset.Zero) { drawPath(path, brush) }
    }
}
