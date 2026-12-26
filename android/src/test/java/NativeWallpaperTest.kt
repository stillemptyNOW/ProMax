package io.github.stillemptynow.promax

import java.io.ByteArrayInputStream
import javax.crypto.AEADBadTagException
import javax.crypto.spec.SecretKeySpec
import org.junit.Assert.*
import org.junit.Test

class NativeWallpaperTest {
    @Test fun scopeAndFallbackAreAccountSpecific() {
        assertThrows(IllegalArgumentException::class.java) { NativeWallpaperScope(0) }
        assertThrows(IllegalArgumentException::class.java) { NativeWallpaperScope(-1) }
        assertThrows(IllegalArgumentException::class.java) { NativeWallpaperScope(1, 0) }
        val chat = NativeWallpaperScope(1, -42)
        assertEquals(NativeWallpaperScope(1), chat.global)
        assertNotEquals(chat, NativeWallpaperScope(2, -42))
        assertNotEquals(chat.storageName, chat.global.storageName)
        assertFalse(chat.storageName.contains("/") || chat.storageName.contains("\\"))
    }

    @Test fun boundsAndStreamsAreLimitedBeforeDecode() {
        assertEquals(1920 to 960, NativeWallpaperLimits.fittedSize(4000, 2000))
        assertEquals(960 to 1920, NativeWallpaperLimits.fittedSize(2000, 4000))
        assertEquals(12 to 15, NativeWallpaperLimits.fittedSize(12, 15))
        assertThrows(IllegalArgumentException::class.java) { NativeWallpaperLimits.fittedSize(0, 50) }
        assertThrows(IllegalArgumentException::class.java) { NativeWallpaperLimits.fittedSize(16000, 16000) }
        val bytes = byteArrayOf(1, 2, 3)
        assertArrayEquals(bytes, NativeWallpaperLimits.read(ByteArrayInputStream(bytes), 3))
        assertThrows(IllegalArgumentException::class.java) { NativeWallpaperLimits.read(ByteArrayInputStream(bytes), 2) }
    }

    @Test fun encryptedFilesCannotBeReusedAcrossScopeAndTamperingFails() {
        val key = SecretKeySpec(ByteArray(32) { it.toByte() }, "AES")
        val chat = NativeWallpaperScope(1, -42)
        val syntheticBytes = byteArrayOf(1, 2, 3, 4)
        val ciphertext = NativeWallpaperCipher.seal(key, chat, syntheticBytes)
        assertArrayEquals(syntheticBytes, NativeWallpaperCipher.open(key, chat, ciphertext))
        assertFalse(ciphertext.contentEquals(NativeWallpaperCipher.seal(key, chat, syntheticBytes)))
        assertThrows(AEADBadTagException::class.java) { NativeWallpaperCipher.open(key, NativeWallpaperScope(2, -42), ciphertext) }
        assertThrows(AEADBadTagException::class.java) { NativeWallpaperCipher.open(key, chat.global, ciphertext) }
        val tampered = ciphertext.copyOf().apply { this[lastIndex] = (this[lastIndex].toInt() xor 1).toByte() }
        assertThrows(AEADBadTagException::class.java) { NativeWallpaperCipher.open(key, chat, tampered) }
    }
}
