package io.github.stillemptynow.promax

import androidx.compose.ui.graphics.toArgb
import org.junit.Assert.*
import org.junit.Test
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow

class CompactAndroidComponentsTest {
    private fun date(year:Int,month:Int,day:Int,hour:Int,minute:Int):Long =
        Calendar.getInstance().apply {
            clear()
            set(year,month-1,day,hour,minute)
        }.timeInMillis

    private fun format(pattern:String,time:Long) =
        SimpleDateFormat(pattern,Locale.getDefault()).format(Date(time))

    @Test fun roomTimestampsUseActualKnownDatesOnly() {
        val now = date(2026,12,26,10,15)
        assertNull(proMaxRoomTime(0,now))
        assertNull(proMaxRoomTime(-1,now))
        assertNull(proMaxRoomTime(Long.MAX_VALUE,now))
        val today = date(2026,12,26,9,5)
        val earlier = date(2026,12,25,9,5)
        val previousYear = date(2025,12,25,9,5)
        assertEquals(format("HH:mm",today),proMaxRoomTime(today,now))
        assertEquals(format("dd.MM",earlier),proMaxRoomTime(earlier,now))
        assertEquals(format("dd.MM.yy",previousYear),proMaxRoomTime(previousYear,now))
    }

    private fun luminance(value:Int):Double {
        fun channel(shift:Int):Double {
            val s = ((value ushr shift) and 255)/255.0
            return if (s<=0.04045) s/12.92 else ((s+0.055)/1.055).pow(2.4)
        }
        return channel(16)*0.2126 + channel(8)*0.7152 + channel(0)*0.0722
    }

    private fun contrast(a:Int,b:Int):Double {
        val x=luminance(a)
        val y=luminance(b)
        return (max(x,y)+0.05)/(min(x,y)+0.05)
    }

    @Test fun mutedOutgoingStillHasReadableTextAndMetadata() {
        val outgoing = ProMaxPalette.outgoing.toArgb()
        assertTrue(contrast(0xfff3f3f7.toInt(),outgoing)>=4.5)
        assertTrue(contrast(0xffe5e5e5.toInt(),outgoing)>=4.5)
        assertEquals(0xff000000.toInt(),ProMaxPalette.black.toArgb())
        assertTrue(contrast(ProMaxPalette.oledMessageOutline.toArgb(),ProMaxPalette.black.toArgb())>=3.0)
        assertTrue(contrast(ProMaxPalette.oledMetadata.toArgb(),ProMaxPalette.black.toArgb())>=4.5)
    }
}
