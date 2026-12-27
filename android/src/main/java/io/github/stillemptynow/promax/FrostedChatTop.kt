package io.github.stillemptynow.promax

import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlurEffect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TileMode
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.layer.drawLayer
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.rememberGraphicsLayer
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import kotlin.math.ceil

// A display-list-only backdrop, never a bitmap readback or a second message
// composition. Only the strip under the overlaid header is rasterized with
// RenderEffect. The normal list remains sharp. API<31/large fonts use the
// existing non-overlapping header, and software canvases use a solid strip.
@Composable internal fun Modifier.frostedChatTop(headerHeight:Dp):Modifier {
    val content = rememberGraphicsLayer()
    val strip = rememberGraphicsLayer()
    val density = LocalDensity.current
    val radius = with(density) { 9.dp.toPx() }
    val effect = remember(radius) { BlurEffect(radius,radius,TileMode.Clamp) }
    return drawWithContent {
        val top = headerHeight.toPx().coerceIn(0f,size.height)
        if (top<=0f || size.width<=0f) {
            drawContent()
        } else if (!drawContext.canvas.nativeCanvas.isHardwareAccelerated) {
            drawContent()
            drawRect(Color.Black,size=Size(size.width,top))
        } else {
            content.record { this@drawWithContent.drawContent() }
            drawLayer(content)
            // Include enough pixels below the top strip for the Gaussian
            // kernel while keeping the offscreen effect bounded in height.
            val stripSize = IntSize(ceil(size.width).toInt().coerceAtLeast(1),
                ceil((top+radius*3).coerceAtMost(size.height)).toInt().coerceAtLeast(1))
            strip.record(size=stripSize) {
                drawRect(Color.Black)
                drawLayer(content)
            }
            strip.renderEffect=effect
            clipRect(bottom=top) { drawLayer(strip) }
        }
    }
}
