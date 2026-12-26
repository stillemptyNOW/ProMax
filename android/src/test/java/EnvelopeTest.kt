package io.github.stillemptynow.promax

import org.junit.Test
import org.junit.Assert.*
import javax.crypto.KeyGenerator

class EnvelopeTest {
    @Test fun encryptedStorage() {
        val generator = KeyGenerator.getInstance("AES")
        val key = generator.generateKey()
        val data = "Привет 🦊".toByteArray()
        val sealed = Envelope.seal(key, data)
        assertArrayEquals(data, Envelope.open(key, sealed))
        assertFalse(sealed.contentEquals(Envelope.seal(key, data)))
        assertThrows(Exception::class.java) { Envelope.open(generator.generateKey(), sealed) }
        sealed[12] = (sealed[12].toInt() xor 1).toByte()
        assertThrows(Exception::class.java) { Envelope.open(key, sealed) }
    }
}
