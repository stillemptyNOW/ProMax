package io.github.stillemptynow.promax

import org.json.JSONArray
import org.json.JSONObject
import java.nio.ByteBuffer
import java.util.Base64

// Pure codecs only: no URL fetching, preference mutation or history writes.
internal enum class NativeAppearance {
    system, light, dark, oled;

    companion object {
        val androidSupported = setOf(dark,oled)
        fun restoreAndroid(raw: String?): NativeAppearance = if (raw == "oled") oled else dark
    }
}

internal data class NativeSettingsPatch(
    val showGreeting: Boolean? = null,
    val confirmFirst: Boolean? = null,
    val confirmCalls: Boolean? = null,
    val appearance: NativeAppearance? = null
) {
    internal fun fields() = JSONObject().apply {
        showGreeting?.let { put("showGreeting", it) }
        confirmFirst?.let { put("confirmFirst", it) }
        confirmCalls?.let { put("confirmCalls", it) }
        appearance?.let { put("appearance", it.name) }
    }
}

internal data class NativeSettingsPreview(val patch: NativeSettingsPatch, val skipped: List<String>)

private object TransferJson {
    fun objectFrom(bytes: ByteArray, limit: Int, exactVersion: String? = null): JSONObject {
        require(bytes.isNotEmpty() && bytes.size <= limit) { "Invalid transfer size" }
        val text = Charsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(bytes)).toString()
        // Android's JSONObject accepts some non-JSON syntax. Check grammar,
        // duplicate keys, bounded nesting and trailing bytes before parsing.
        val scanner = Scanner(bytes, exactVersion)
        scanner.value(0)
        scanner.space()
        require(scanner.i == bytes.size) { "Trailing JSON data" }
        return JSONObject(text)
    }

    fun encode(fields: JSONObject, limit: Int): ByteArray =
        fields.toString().toByteArray(Charsets.UTF_8).also { require(it.size <= limit) { "Transfer too large" } }

    fun isVersionOne(value: Any?): Boolean = value is Number && value.toDouble() == 1.0

    private class Scanner(val bytes: ByteArray, val exactVersion: String?) {
        var i = 0
        private val next: Int get() = if (i < bytes.size) bytes[i].toInt() and 255 else -1
        fun space() { while (next == 9 || next == 10 || next == 13 || next == 32) i++ }
        private fun take(b: Int): Boolean {
            space()
            if (next != b) return false
            i++
            return true
        }
        private fun expect(b: Int) { require(take(b)) { "Invalid JSON" } }
        private fun string(key: Boolean): String {
            expect(34)
            val start = i
            while (next >= 0) {
                val b = next
                i++
                if (b == 34) return if (key) String(bytes, start, i - 1 - start, Charsets.US_ASCII) else ""
                require(b >= 32) { "Invalid JSON string" }
                if (key) {
                    require(b in 65..90 || b in 97..122 || b in 48..57 || b == 95) { "Invalid key" }
                } else if (b == 92) {
                    val e = next
                    require(e >= 0)
                    i++
                    if (e == 117) repeat(4) {
                        require(next in 48..57 || next in 65..70 || next in 97..102)
                        i++
                    } else require(e in intArrayOf(34,92,47,98,102,110,114,116))
                }
            }
            throw IllegalArgumentException("Unterminated string")
        }

        fun value(depth: Int) {
            require(depth <= 8) { "JSON nesting too deep" }
            space()
            when (next) {
                123 -> {
                    i++
                    if (take(125)) return
                    val keys = mutableSetOf<String>()
                    do {
                        val key = string(true)
                        require(key.isNotEmpty() && key.length <= 64 && keys.size < 64 && keys.add(key)) { "Duplicate or invalid JSON key" }
                        expect(58)
                        space()
                        val start = i
                        value(depth+1)
                        // Check the raw root token before JSONObject can round
                        // a fractional/exponent version to the expected integer.
                        if (depth == 0 && key == "version" && exactVersion != null) {
                            require(String(bytes,start,i-start,Charsets.US_ASCII) == exactVersion) { "Invalid settings version" }
                        }
                    } while (take(44))
                    expect(125)
                }
                91 -> {
                    i++
                    if (take(93)) return
                    var count = 0
                    do {
                        require(++count <= DeletedArchiveCodec.MAX_RECORDS)
                        value(depth+1)
                    } while (take(44))
                    expect(93)
                }
                34 -> string(false)
                else -> {
                    val start = i
                    while (next >= 0 && next !in intArrayOf(9,10,13,32,44,93,125)) i++
                    require(start < i && i-start <= 64)
                    val token = String(bytes, start, i-start, Charsets.US_ASCII)
                    require(token == "true" || token == "false" || token == "null" || number.matches(token))
                }
            }
        }

        companion object { private val number = Regex("""-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?""") }
    }
}

internal object NativeSettingsLink {
    const val MAX_LENGTH = 16_384
    private val prefixes = listOf("https://proma-x.xyz/settings#", "https://boriskino.qd.je/settings#", "promax://settings#")
    private val allowedBase64 = Regex("[A-Za-z0-9_-]+")

    private fun base64url(bytes: ByteArray) = Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)

    fun encode(settings: NativeSettingsPatch): String {
        val fields = settings.fields()
        require(fields.length() != 0)
        val version = if (settings.appearance == NativeAppearance.oled) 2 else 1
        val bytes = TransferJson.encode(JSONObject().put("format","ProMaxNativeSettings").put("version",version).put("settings",fields), MAX_LENGTH)
        return (prefixes.first() + "native" + version + "." + base64url(bytes)).also { require(it.toByteArray().size <= MAX_LENGTH) }
    }

    fun preview(link: String, supportsAppearance: Boolean): NativeSettingsPreview =
        preview(link, if (supportsAppearance) NativeAppearance.entries.toSet() else emptySet())

    fun preview(link: String, supportedAppearances: Set<NativeAppearance>): NativeSettingsPreview {
        require(link.toByteArray().size <= MAX_LENGTH)
        val trimmed = link.trim()
        val prefix = prefixes.firstOrNull { trimmed.startsWith(it) } ?: throw IllegalArgumentException("Unsupported settings link")
        val fragment = trimmed.removePrefix(prefix)
        val nativeVersion = when {
            fragment.startsWith("native1.") -> 1
            fragment.startsWith("native2.") -> 2
            else -> 0
        }
        require(nativeVersion != 0 || fragment.startsWith("v1.")) { "Unsupported settings link version" }
        val encoded = fragment.drop(if (nativeVersion != 0) 8 else 3)
        require(allowedBase64.matches(encoded))
        val data = Base64.getUrlDecoder().decode(encoded)
        require(base64url(data) == encoded)
        val document = TransferJson.objectFrom(data, MAX_LENGTH, exactVersion = if (nativeVersion == 2) "2" else "1")
        require(document.keys().asSequence().toSet() == setOf("format","version","settings"))
        val settings = document.optJSONObject("settings") ?: throw IllegalArgumentException("Invalid settings")
        require(settings.length() > 0)

        // Old portable v1 links: map only the exact, known theme subset.
        if (nativeVersion == 0) {
            val keys = settings.keys().asSequence().toSet()
            require(document.opt("format") == "ProMax" &&
                (keys == setOf("app_theme_mode") || keys == setOf("app_theme_mode","app_amoled"))) { "Unsupported legacy settings" }
            val raw = settings.opt("app_theme_mode") as? String ?: throw IllegalArgumentException("Invalid theme")
            var appearance = NativeAppearance.valueOf(raw)
            require(appearance != NativeAppearance.oled)
            if ("app_amoled" in keys) {
                val enabled = settings.opt("app_amoled") as? Boolean ?: throw IllegalArgumentException("Invalid theme")
                require(!enabled || appearance == NativeAppearance.dark)
                if (enabled) appearance = NativeAppearance.oled
            }
            require(appearance in supportedAppearances) { "Unsupported theme" }
            return NativeSettingsPreview(NativeSettingsPatch(appearance=appearance),emptyList())
        }

        require(document.opt("format") == "ProMaxNativeSettings")
        require((nativeVersion == 2) == (settings.opt("appearance") == "oled")) { "Unsupported theme version" }
        var patch = NativeSettingsPatch()
        val skipped = mutableListOf<String>()
        for (key in settings.keys()) {
            val value = settings.opt(key)
            when (key) {
                "showGreeting" -> patch = patch.copy(showGreeting=value as? Boolean ?: throw IllegalArgumentException("Invalid setting"))
                "confirmFirst" -> patch = patch.copy(confirmFirst=value as? Boolean ?: throw IllegalArgumentException("Invalid setting"))
                "confirmCalls" -> patch = patch.copy(confirmCalls=value as? Boolean ?: throw IllegalArgumentException("Invalid setting"))
                "appearance" -> {
                    val raw = value as? String ?: throw IllegalArgumentException("Invalid theme")
                    val appearance = NativeAppearance.valueOf(raw)
                    if (appearance in supportedAppearances) patch = patch.copy(appearance=appearance) else skipped.add(key)
                }
                else -> throw IllegalArgumentException("Unknown setting")
            }
        }
        require(patch.fields().length() > 0) { "No supported settings" }
        return NativeSettingsPreview(patch,skipped.sorted())
    }
}

// Plaintext inside a FUTURE authenticated encrypted envelope, not an export file.
// Matching accountId is validation, not authentication.
internal data class DeletedArchiveRecord(
    val accountId: String,
    val chatId: String,
    val messageId: String,
    val senderId: String,
    val time: String,
    val text: String
) {
    internal val key get() = chatId to messageId
    internal fun fields() = JSONObject().put("accountId",accountId).put("chatId",chatId)
        .put("messageId",messageId).put("senderId",senderId).put("time",time).put("text",text).put("deleted",true)
}

internal data class DeletedArchivePayload(val accountId: String, val messages: List<DeletedArchiveRecord>)

internal object DeletedArchiveCodec {
    const val MAX_BYTES = 16*1024*1024
    const val MAX_RECORDS = 10_000
    const val MAX_TEXT_BYTES = 32_768
    private val ids = Regex("[A-Za-z0-9_-]{1,128}")

    private fun positive(value: String): Boolean =
        value.toLongOrNull()?.let { it > 0 && it.toString() == value } ?: false

    private fun valid(row: DeletedArchiveRecord, account: String): Boolean {
        val chat = row.chatId.toLongOrNull() ?: return false
        val time = row.time.toLongOrNull() ?: return false
        // Own deleted messages are never valid archive records. This is only
        // a structural exclusion; v1 does not prove receipt or protection.
        return row.accountId == account && positive(row.senderId) && row.senderId != account && chat != 0L && chat.toString() == row.chatId &&
            positive(row.time) && time <= 253_402_300_799_999L && ids.matches(row.messageId) &&
            Charsets.UTF_8.newEncoder().canEncode(row.text) && row.text.toByteArray().size <= MAX_TEXT_BYTES && !row.text.contains('\u0000')
    }

    private fun checked(payload: DeletedArchivePayload, currentAccount: String): DeletedArchivePayload {
        require(positive(currentAccount) && payload.accountId == currentAccount) { "Account mismatch" }
        require(payload.messages.size <= MAX_RECORDS) { "Too many messages" }
        val seen = linkedMapOf<Pair<String,String>,DeletedArchiveRecord>()
        var textBytes = 0L
        for (row in payload.messages) {
            require(valid(row,currentAccount)) { "Invalid record" }
            val old = seen[row.key]
            if (old != null) require(old == row) { "Conflicting duplicate" }
            else {
                textBytes += row.text.toByteArray().size
                require(textBytes <= MAX_BYTES) { "Transfer too large" }
                seen[row.key] = row
            }
        }
        return DeletedArchivePayload(currentAccount,seen.values.toList())
    }

    // Never persist or share the return value as the transfer file.
    fun encodeForEncryption(payload: DeletedArchivePayload, currentAccount: String): ByteArray {
        val validated = checked(payload,currentAccount)
        return TransferJson.encode(JSONObject().put("format","ProMaxDeletedPayload").put("version",1)
            .put("accountId",validated.accountId).put("messages",JSONArray().apply { validated.messages.forEach { put(it.fields()) } }),MAX_BYTES)
    }

    fun decodeAfterDecryption(data: ByteArray, currentAccount: String): DeletedArchivePayload {
        val root = TransferJson.objectFrom(data,MAX_BYTES)
        require(root.keys().asSequence().toSet() == setOf("format","version","accountId","messages") &&
            root.opt("format") == "ProMaxDeletedPayload" && TransferJson.isVersionOne(root.opt("version")))
        val account = root.opt("accountId") as? String ?: throw IllegalArgumentException("Invalid account")
        require(positive(currentAccount) && account == currentAccount) { "Account mismatch" }
        val messages = root.optJSONArray("messages") ?: throw IllegalArgumentException("Invalid messages")
        require(messages.length() <= MAX_RECORDS)
        val rows = (0 until messages.length()).map { i ->
            val row = messages.getJSONObject(i)
            require(row.keys().asSequence().toSet() == setOf("accountId","chatId","messageId","senderId","time","text","deleted") &&
                row.opt("deleted") == true)
            fun string(key: String) = row.opt(key) as? String ?: throw IllegalArgumentException("Invalid record")
            DeletedArchiveRecord(string("accountId"),string("chatId"),string("messageId"),string("senderId"),string("time"),string("text"))
        }
        return checked(DeletedArchivePayload(account,rows),currentAccount)
    }

    // Call with the current authorized account immediately before storage commit.
    fun merged(existing: DeletedArchivePayload, incoming: DeletedArchivePayload, currentAccount: String): Pair<DeletedArchivePayload,Int> {
        val local = checked(existing,currentAccount)
        val imported = checked(incoming,currentAccount)
        val keys = local.messages.map { it.key }.toMutableSet()
        val additions = imported.messages.filter { keys.add(it.key) }
        val result = DeletedArchivePayload(currentAccount,local.messages+additions)
        encodeForEncryption(result,currentAccount) // Reject an oversized merge, preserving old state.
        return result to additions.size
    }
}
