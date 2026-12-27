package io.github.stillemptynow.promax

import java.time.Instant
import java.time.ZoneId
import kotlin.math.min

/** The same measurements as iOS OutlineBubbleShape, in design units (dp on Android). */
internal object ConversationOutline {
    const val gutter = 6f
    const val stroke = .65f

    interface Pen {
        fun move(x:Float, y:Float)
        fun line(x:Float, y:Float)
        fun quad(cx:Float, cy:Float, x:Float, y:Float)
        fun close()
    }

    /** rightSide is physical. The Compose adapter resolves own/incoming and layout direction. */
    fun trace(width:Float, height:Float, density:Float, rightSide:Boolean, terminal:Boolean, pen:Pen) {
        if (!width.isFinite() || !height.isFinite() || !density.isFinite() || density <= 0f) return
        val inset = (stroke / 2f + .25f) * density
        if (width <= 2f*inset || height <= 2f*inset) return
        val innerW = width - 2f*inset
        val bottom = height - 2f*inset
        val g = min(gutter*density, innerW/4f)
        val right = innerW-g
        val r = min(14f*density, min(right,bottom)/2f)
        fun x(value:Float) = if (rightSide) inset+value else width-inset-value
        fun y(value:Float) = inset+value
        fun line(px:Float,py:Float) = pen.line(x(px),y(py))
        fun quad(cx:Float,cy:Float,px:Float,py:Float) = pen.quad(x(cx),y(cy),x(px),y(py))
        pen.move(x(r),y(0f))
        line(right-r,0f)
        quad(right,0f,right,r)
        line(right,bottom-r)
        if (terminal) {
            quad(right,bottom-r*.22f,right+g,bottom-r*.08f)
            quad(right+g*.42f,bottom,right-r*.25f,bottom-r*.18f)
            quad(right-r*.53f,bottom,right-r,bottom)
        } else quad(right,bottom,right-r,bottom)
        line(r,bottom)
        quad(0f,bottom,0f,bottom-r)
        line(0f,r)
        quad(0f,0f,r,0f)
        pen.close()
    }

    fun canJoin(earlierSender:Long, earlierTime:Long, laterSender:Long, laterTime:Long, zone:ZoneId):Boolean {
        if (earlierSender<=0 || earlierSender!=laterSender ||
            earlierTime !in 1L..253_402_300_799_999L || laterTime !in earlierTime..253_402_300_799_999L ||
            laterTime-earlierTime>180_000L) return false
        return Instant.ofEpochMilli(earlierTime).atZone(zone).toLocalDate() ==
            Instant.ofEpochMilli(laterTime).atZone(zone).toLocalDate()
    }
}
