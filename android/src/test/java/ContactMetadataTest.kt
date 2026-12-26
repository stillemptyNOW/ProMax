package io.github.stillemptynow.promax

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class ContactMetadataTest {
    @Test fun strictId() {
        assertEquals(123456L, ContactMetadata.parseID(" 123456 "))
        listOf("", "0", "-1", "+123", "12 34", "user123", "１２３", "9999999999999999999999").forEach {
            assertNull(ContactMetadata.parseID(it))
        }
    }

    @Test fun exactServerMetadata() {
        val payload = JSONObject("""{"contacts":[{"id":8,"registrationTime":1740000000000},{"id":7,"registrationTime":1750000000000,"names":[{"type":"ONEME","name":"Demo"}]}]}""")
        val now = 1767268800000L
        val found = ContactMetadata.exact(payload, 7, now)
        assertEquals(7L, found?.id)
        assertEquals("Demo", found?.name)
        assertEquals(1750000000000L, found?.registrationTime)
        assertNull(ContactMetadata.exact(payload, 9, now))
        listOf(0L, -1L, "1750000000000", true, 1767268900000L, 123.5).forEach {
            assertNull(ContactMetadata.registrationTime(it, now))
        }
        assertNull(ContactMetadata.exact(JSONObject("""{"contacts":[{"id":7}]}"""), 7)?.registrationTime)
    }

    @Test fun rejectStaleAccountOrConnection() {
        assertTrue(ContactMetadata.accepts(1,2,1,2,true))
        assertFalse(ContactMetadata.accepts(1,2,3,2,true))
        assertFalse(ContactMetadata.accepts(1,2,1,3,true))
        assertFalse(ContactMetadata.accepts(1,2,1,2,false))
    }
}
