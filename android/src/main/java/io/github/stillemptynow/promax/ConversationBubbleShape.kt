package io.github.stillemptynow.promax

import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection

internal class ConversationBubbleShape(private val own:Boolean, private val terminal:Boolean) : Shape {
    override fun createOutline(size:Size, layoutDirection:LayoutDirection, density:Density):Outline.Generic {
        val path = Path()
        val rightSide = own == (layoutDirection == LayoutDirection.Ltr)
        ConversationOutline.trace(size.width,size.height,density.density,rightSide,terminal,object:ConversationOutline.Pen {
            override fun move(x:Float,y:Float) = path.moveTo(x,y)
            override fun line(x:Float,y:Float) = path.lineTo(x,y)
            override fun quad(cx:Float,cy:Float,x:Float,y:Float) = path.quadraticTo(cx,cy,x,y)
            override fun close() = path.close()
        })
        return Outline.Generic(path)
    }
}

/** Ink is centered on the same inset path as the fill; do not ceil it to a whole dp. */
internal fun Modifier.oledBubbleInk(shape:ConversationBubbleShape) = drawWithCache {
    val path = shape.createOutline(size,layoutDirection,this).path
    val pen = Stroke(width=ConversationOutline.stroke*density,join=StrokeJoin.Round)
    onDrawWithContent {
        drawPath(path,Color.Black)
        drawContent()
        drawPath(path,Color.White.copy(alpha=.86f),style=pen)
    }
}
