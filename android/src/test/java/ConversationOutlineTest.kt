package io.github.stillemptynow.promax

import java.time.Instant
import java.time.ZoneId
import org.junit.Assert.*
import org.junit.Test

class ConversationOutlineTest {
    private data class Mark(val op:String,val pts:List<Float>)
    private fun path(w:Float,h:Float,scale:Float=1f,right:Boolean=true,end:Boolean=true):List<Mark> {
        val marks=mutableListOf<Mark>()
        ConversationOutline.trace(w,h,scale,right,end,object:ConversationOutline.Pen {
            override fun move(x:Float,y:Float) { marks+=Mark("M",listOf(x,y)) }
            override fun line(x:Float,y:Float) { marks+=Mark("L",listOf(x,y)) }
            override fun quad(cx:Float,cy:Float,x:Float,y:Float) { marks+=Mark("Q",listOf(cx,cy,x,y)) }
            override fun close() { marks+=Mark("Z",emptyList()) }
        })
        return marks
    }
    @Test fun noInkOnEmptyOrCorruptBounds() {
        for (wh in listOf(0f to 80f,80f to -1f,Float.NaN to 100f,Float.POSITIVE_INFINITY to 20f,1f to 50f))
            assertTrue(path(wh.first,wh.second).isEmpty())
        assertTrue(path(40f,40f,0f).isEmpty())
    }
    @Test fun sidesAreExactMirrorsAtAllDensitiesAndHeights() {
        for (s in listOf(1f,1.5f,2.625f,3.5f)) for (h in listOf(9f,26f,32f,48f,72f,200f)) {
            for (end in listOf(true,false)) {
                val w=138f*s
                val a=path(w,h*s,s,true,end);val b=path(w,h*s,s,false,end)
                assertEquals(a.map{it.op},b.map{it.op})
                for ((u,v) in a.zip(b)) for(i in u.pts.indices) {
                    assertEquals(if(i%2==0) w-u.pts[i] else u.pts[i],v.pts[i],.001f)
                    assertTrue(v.pts[i] in 0f..if (i%2==0) w else h*s)
                }
            }
        }
    }
    @Test fun tailNotGatedByHeightAndNoTailOnIntermediateBubbles() {
        for (s in listOf(1f,3f)) for (h in listOf(18f,24f,29f,60f,130f)) {
            val a=path(108f*s,h*s,s,true,true)
            val b=path(108f*s,h*s,s,true,false)
            val maxX={ p:List<Mark> -> p.flatMap{it.pts.chunked(2)}.maxOf{it.first()} }
            assertEquals(6f*s,maxX(a)-maxX(b),.001f)
            assertEquals(a.take(4),b.take(4)) // same top radii, same start of the outer corner
            assertEquals(6,a.count{it.op=="Q"})
            assertEquals(4,b.count{it.op=="Q"})
            assertEquals("Z",a.last().op)
        }
    }
    private val zone=ZoneId.of("Asia/Yekaterinburg")
    private val now=Instant.parse("2026-12-27T18:00:00Z").toEpochMilli()
    @Test fun joinsThroughInclusiveThreeMinuteBoundary() {
        assertTrue(ConversationOutline.canJoin(1,now,1,now,zone))
        assertTrue(ConversationOutline.canJoin(1,now,1,now+180000L,zone))
        assertFalse(ConversationOutline.canJoin(1,now,1,now+180001L,zone))
    }
    @Test fun neverJoinsUnknownSenderInvalidTimeOrDifferentSender() {
        assertFalse(ConversationOutline.canJoin(1,now,2,now,zone))
        assertFalse(ConversationOutline.canJoin(0,now,0,now,zone))
        assertFalse(ConversationOutline.canJoin(1,now,1,now-1,zone))
        assertFalse(ConversationOutline.canJoin(1,0,1,0,zone))
        assertFalse(ConversationOutline.canJoin(1,Long.MAX_VALUE,1,Long.MAX_VALUE,zone))
    }
    @Test fun splitsAtLocalMidnightButNotAcrossTheSameUtcDay() {
        val at=Instant.parse("2026-12-27T18:59:50Z").toEpochMilli()
        assertFalse(ConversationOutline.canJoin(1,at,1,at+20000L,zone))
        assertTrue(ConversationOutline.canJoin(1,at,1,at+20000L,ZoneId.of("UTC")))
    }
}
