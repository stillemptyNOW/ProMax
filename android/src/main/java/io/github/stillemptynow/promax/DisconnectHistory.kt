package io.github.stillemptynow.promax

import javax.crypto.KeyGenerator
import javax.crypto.SecretKey

// Warm disconnect only. No account discovery or persisted recovery key.
// Capture proven ordinary locally sent lines still visible at disconnect.
// History alone does not establish that arbitrary text isn't a control record.
internal fun disconnectSnapshot(
    scope: ReceiptScope, room: Room, visible: List<Line>, locked: Set<Long>?,
    archived: Set<Long>?, savedAt: Long
): CachedHistorySnapshot? {
    if (scope.owner <= 0 || scope.chat == 0L || scope.chat != room.id ||
        room.receipt?.scope != scope || locked == null || scope.chat in locked ||
        archived == null || scope.chat in archived || savedAt <= 0) return null
    val rows = visible.takeLast(50).filter {
        it.displayScope == scope && it.confirmed == scope && it.deleteProof == scope &&
            it.sender == scope.owner && it.strictRegularPayload && it.fire == 0L &&
            it.quote == null && it.quoteSender == null && it.replyReference == null && !it.unavailableReply &&
            it.time > 0 && deletionMessageId(it.id) != null && it.text.isNotBlank() &&
            it.text.length <= 4096
    }.map { CachedHistoryLine(it.id,it.time,it.sender,it.text,"") }
    if (rows.isEmpty()) return null
    return CachedHistorySnapshot(scope.owner,savedAt,
        listOf(CachedHistoryRoom(room.id,"","",rows.last().time,rows)))
}

internal class DisconnectHistory(private val owner: Long, private val epoch: Int) {
    private var key: SecretKey? = null
    private var bytes: ByteArray? = null
    private var revoked = false

    @Synchronized fun save(snapshot: CachedHistorySnapshot) {
        check(!revoked && bytes == null && snapshot.account == owner)
        val secret = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()
        bytes = OfflineHistoryCipher.seal(snapshot,owner,secret)
        key = secret
    }

    @Synchronized fun read(account: Long, generation: Int): CachedHistorySnapshot? {
        if (revoked || account != owner || generation != epoch) return null
        return OfflineHistoryCipher.open(bytes ?: return null,owner,key ?: return null)
    }

    @Synchronized fun revoke() {
        revoked = true
        bytes?.fill(0)
        bytes = null
        key = null
    }
}
