package io.github.stillemptynow.promax

import javax.crypto.spec.SecretKeySpec
import org.junit.Assert.*
import org.junit.Test

class OfflineHistoryCacheTest {
    private val item = CachedHistoryLine("test-1", 100, 1, "Synthetic only", "")
    private fun snapshot(account: Long = 1, lines: List<CachedHistoryLine> = listOf(item)) =
        CachedHistorySnapshot(account, 123, listOf(CachedHistoryRoom(-7, "Test", item.text, 100, lines)))

    private fun rejects(block: () -> Unit) {
        try { block(); fail("Expected validation or authentication failure") } catch (_: Exception) {}
    }

    @Test fun authenticatedRoundTripAndIsolation() {
        val key = SecretKeySpec(ByteArray(32) { 1 }, "AES")
        val value = snapshot()
        val one = OfflineHistoryCipher.seal(value, 1, key)
        val two = OfflineHistoryCipher.seal(value, 1, key)
        assertFalse(one.contentEquals(two))
        assertEquals(value, OfflineHistoryCipher.open(one, 1, key))
        assertFalse(one.toList().windowed(item.text.toByteArray().size).any { it == item.text.toByteArray().toList() })
        rejects { OfflineHistoryCipher.open(one, 2, key) }
        rejects { OfflineHistoryCipher.open(one, 1, SecretKeySpec(ByteArray(32) { 2 }, "AES")) }
        rejects { OfflineHistoryCipher.open(one.copyOf().apply { this[15] = (this[15].toInt() xor 1).toByte() }, 1, key) }
        rejects { OfflineHistoryCipher.seal(value, 2, key) }
    }

    @Test fun rejectsBoundsDuplicatesTruncationAndTrailingBytes() {
        rejects { OfflineHistoryCodec.encode(snapshot(lines = listOf(item, item)), 1) }
        rejects { OfflineHistoryCodec.encode(snapshot(lines = listOf(item.copy(text = "X".repeat(OfflineHistoryCodec.MAX_TEXT + 1)))), 1) }
        val data = OfflineHistoryCodec.encode(snapshot(), 1)
        rejects { OfflineHistoryCodec.decode(data.copyOf(data.size - 1), 1) }
        rejects { OfflineHistoryCodec.decode(data + byteArrayOf(0), 1) }
        rejects { OfflineHistoryCodec.decode(data, 2) }
    }

    @Test fun partialPageKeepsHistoryAndRemovalClearsPreview() {
        val room = snapshot().rooms.single()
        assertEquals(room, room.merging(emptyList()))
        val newest = CachedHistoryLine("test-2", 101, 1, "Second", "")
        val merged = room.merging(listOf(newest))
        assertEquals(listOf(item, newest), merged.messages)
        assertEquals(newest.text, merged.preview)
        val erased = merged.merging(emptyList(), setOf(newest.id))
        assertEquals(listOf(item), erased.messages)
        assertEquals(item.text, erased.preview)
    }
}
