package io.github.stillemptynow.promax
import org.junit.Assert.*
import org.junit.Test
import java.text.BreakIterator
import java.util.Locale

class ChatHeaderOcclusionTest {
    @Test fun physicalTopIsEndInTheReversedList() {
        assertTrue(readReceiptVisibleBelowHeader(440,100,0,600,100,true))
        assertFalse(readReceiptVisibleBelowHeader(441,100,0,600,100,true))
        assertFalse(readReceiptVisibleBelowHeader(505,80,0,600,100,true))
        assertTrue(readReceiptVisibleBelowHeader(60,100,0,600,100,false))
        assertFalse(readReceiptVisibleBelowHeader(59,100,0,600,100,false))
        assertFalse(readReceiptVisibleBelowHeader(0,80,0,600,100,false))
    }
    @Test fun occlusionNeverMakesReadReceiptEasier() {
        for (start in listOf(-25,0,20))
            for (end in listOf(start+1,start+80,start+600))
                for (offset in -100..700 step 13)
                    for (size in listOf(0,1,13,100,1000,Int.MAX_VALUE))
                        for (covered in listOf(0,1,52,150,Int.MAX_VALUE))
                            for (reverse in listOf(false,true)) {
                                val original=readReceiptVisible(offset,size,start,end)
                                val current=readReceiptVisibleBelowHeader(offset,size,start,end,covered,reverse)
                                assertFalse(current && !original)
                                if (covered==0) assertEquals(original,current)
                            }
    }
    @Test fun impossibleOrExtremeGeometryFailsClosed() {
        assertFalse(readReceiptVisibleBelowHeader(0,100,0,100,100,true))
        assertFalse(readReceiptVisibleBelowHeader(0,100,10,5,1,false))
        assertFalse(readReceiptVisibleBelowHeader(0,100,0,100,-1,true))
        assertFalse(readReceiptVisibleBelowHeader(Int.MAX_VALUE,100,Int.MIN_VALUE,Int.MAX_VALUE,1,true))
    }
    @Test fun generatedSeparatorKeepsLastWordAndStampTogetherWithoutRewritingText() {
        val message="Напиши, когда будешь рядом"
        // A Compose InlineTextContent measured Placeholder replaces its
        // alternate text as a single object. Raw '12:02' text would add a
        // separate colon/number break, unlike the actual footer layout.
        val stamp="￼"
        val combined=message+OLED_STAMP_JOINER+stamp
        assertTrue(combined.startsWith(message))
        val breaker=BreakIterator.getLineInstance(Locale.ROOT)
        breaker.setText(combined)
        val boundaries=mutableListOf<Int>()
        var i=breaker.first()
        while (i!=BreakIterator.DONE) { boundaries.add(i);i=breaker.next() }
        assertFalse(boundaries.any { it in message.length until combined.length })
        assertTrue(boundaries.any { it in 1 until message.length })
    }
}
