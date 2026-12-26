package io.github.stillemptynow.promax

import java.io.ByteArrayOutputStream
import java.io.InputStream
import javax.crypto.Cipher
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import kotlin.math.roundToInt

/** Account-wide default and chat overrides never share a namespace. */
internal data class NativeWallpaperScope(val accountId: Long, val chatId: Long? = null) {
    init { require(accountId > 0 && chatId != 0L) }
    val global get() = NativeWallpaperScope(accountId)
    val storageName get() = if (chatId == null) "a$accountId-global.bin" else "a$accountId-chat-$chatId.bin"
}

internal object NativeWallpaperLimits {
    const val maxInputBytes = 24 * 1024 * 1024
    const val maxStoredBytes = 3 * 1024 * 1024
    const val maxSide = 1920
    const val maxSourcePixels = 64_000_000L

    fun fittedSize(width: Int, height: Int): Pair<Int, Int> {
        require(width in 1..16000 && height in 1..16000 && width.toLong() * height <= maxSourcePixels)
        val largest = maxOf(width, height)
        if (largest <= maxSide) return width to height
        val ratio = maxSide.toDouble() / largest
        return (width * ratio).roundToInt().coerceIn(1, maxSide) to
                (height * ratio).roundToInt().coerceIn(1, maxSide)
    }

    /** Bounded bytes from a picker stream, even if the provider lies about its size. */
    fun read(input: InputStream, limit: Int = maxInputBytes): ByteArray {
        require(limit in 1..maxInputBytes)
        val output = ByteArrayOutputStream(minOf(limit, 65536))
        val buffer = ByteArray(65536)
        while (true) {
            val count = input.read(buffer)
            if (count < 0) break
            if (count == 0) {
                val value = input.read()
                if (value < 0) break
                require(output.size() < limit) { "Image exceeds size limit" }
                output.write(value)
            } else {
                require(count <= limit - output.size()) { "Image exceeds size limit" }
                output.write(buffer, 0, count)
            }
        }
        return output.toByteArray()
    }
}

/** Standard AES-GCM; scope in AAD prevents moving ciphertext between accounts/chats. */
internal object NativeWallpaperCipher {
    private const val nonceBytes = 12
    private const val tagBytes = 16
    private fun aad(scope: NativeWallpaperScope) = ("ProMax/wallpaper/v1/" + scope.storageName).toByteArray(Charsets.UTF_8)

    fun seal(key: SecretKey, scope: NativeWallpaperScope, data: ByteArray): ByteArray {
        require(data.isNotEmpty() && data.size <= NativeWallpaperLimits.maxStoredBytes)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key)
        require(cipher.iv.size == nonceBytes)
        cipher.updateAAD(aad(scope))
        return cipher.iv + cipher.doFinal(data)
    }

    fun open(key: SecretKey, scope: NativeWallpaperScope, data: ByteArray): ByteArray {
        require(data.size in (nonceBytes + tagBytes + 1)..(NativeWallpaperLimits.maxStoredBytes + nonceBytes + tagBytes))
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(tagBytes * 8, data, 0, nonceBytes))
        cipher.updateAAD(aad(scope))
        return cipher.doFinal(data, nonceBytes, data.size - nonceBytes)
    }
}
