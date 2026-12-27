package io.github.stillemptynow.promax

import org.junit.Assert.*
import org.junit.Test
import java.util.TimeZone

class ListProfilePresentationTest {
    @Test fun initialsMatchIOSWithoutFakeIdentity() {
        assertEquals("СК", ListProfilePresentation.initials("  саша   косов "))
        assertEquals("А", ListProfilePresentation.initials("Алиса (работа)"))
        assertEquals("ЁЛ", ListProfilePresentation.initials("ёлка\u00a0лесная"))
        assertEquals("SS", ListProfilePresentation.initials("ß eins"))
        assertEquals("И\u0306К", ListProfilePresentation.initials("и\u0306ван кот"))
        assertEquals("", ListProfilePresentation.initials("🦊 902 (знакомый)"))
    }
    @Test fun noIdForAnUnconfirmedNumericQueryOrForeignResponse() {
        assertFalse(ListProfilePresentation.mayShowId(14,1,null,false))
        assertFalse(ListProfilePresentation.mayShowId(14,1,13,false))
        assertFalse(ListProfilePresentation.mayShowId(14,0,14,true))
        assertFalse(ListProfilePresentation.mayShowId(0,1,null,true))
        assertTrue(ListProfilePresentation.mayShowId(14,1,14,false))
        assertTrue(ListProfilePresentation.mayShowId(14,1,null,true))
        assertTrue(ListProfilePresentation.mayShowId(1,1,null,false))
    }
    @Test fun datesKeepFourDigitYearAndDeviceTimezone() {
        assertEquals("01.01.2025",ListProfilePresentation.registrationDate(1735689600000L,TimeZone.getTimeZone("UTC")))
        assertEquals("31.12.2024",ListProfilePresentation.registrationDate(1735689600000L,TimeZone.getTimeZone("America/Los_Angeles")))
    }
}
