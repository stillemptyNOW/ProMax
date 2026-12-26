package io.github.stillemptynow.promax

import org.json.JSONObject
import org.junit.Test
import org.junit.Assert.*

class MaxWireTest {
    @Test fun formatting() {
        val message = MessageFormat.parse("🦊 **Привет** и __ты__",true)
        assertEquals("🦊 Привет и ты",message.text)
        assertEquals(3,message.spans.getJSONObject(0).getInt("from"))
        assertEquals(6,message.spans.getJSONObject(0).getInt("length"))
        assertEquals("EMPHASIZED",message.spans.getJSONObject(1).getString("type"))
        assertEquals("**test**",MessageFormat.parse("**test**",false).text)
        assertEquals("**test",MessageFormat.parse("**test",true).text)
    }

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
