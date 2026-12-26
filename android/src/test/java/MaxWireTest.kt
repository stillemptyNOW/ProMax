package io.github.stillemptynow.promax

import org.json.JSONObject
import org.junit.Test
import org.junit.Assert.*

class MaxWireTest {
    @Test fun packetAndTruncation() {
        val fields = JSONObject().put("chatId",-911L).put("getMessages",true).put("text","Привет")
        val packet = MaxWire.packet(49,17,fields)
        val frame = MaxWire.decode(packet)
        assertEquals(17,frame.seq)
        assertEquals(49,frame.op)
        assertEquals(-911L,frame.fields.getLong("chatId"))
        assertTrue(frame.fields.getBoolean("getMessages"))
        assertEquals("Привет",frame.fields.getString("text"))
        for (i in packet.indices) assertThrows(Exception::class.java) { MaxWire.decode(packet.copyOf(i)) }
    }

    @Test fun compressedMessage() {
        val frame = MaxWire.decode(byteArrayOf(10,1,0,9,0,19,1,0,0,6,0x50,0x81.toByte(),0xa2.toByte(),105,100,42))
        assertEquals(42,frame.fields.getInt("id"))
    }
}
