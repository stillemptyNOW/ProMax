package io.github.stillemptynow.promax

import org.json.JSONObject
import java.util.UUID

/** Offline MAX CONFIG codec. No network calls, and no fabricated default values. */
internal class MaxServerPrivacy(val scope: Scope, login: JSONObject) {
    companion object {
        const val CONFIG = 22
        const val NOTIF_CONFIG = 134
    }

    data class Scope(val accountId: Long, val generation: Int) {
        init { require(accountId > 0 && generation >= 0) }
    }

    enum class Audience(val wire: String) { ALL("ALL"), CONTACTS("CONTACTS"), NOBODY("NOBODY") }
    enum class Delivery(val wire: String) { ON("ON"), OFF("OFF") }
    enum class Sound(val wire: String) { STANDARD("oki.aiff"), SILENT("") }

    sealed interface Value {
        fun wire(): Any
        data class Flag(val value: Boolean) : Value { override fun wire() = value }
        data class Who(val value: Audience) : Value { override fun wire() = value.wire }
        data class Push(val value: Delivery) : Value { override fun wire() = value.wire }
        data class AlertSound(val value: Sound) : Value { override fun wire() = value.wire }
    }

    sealed interface Field {
        data object Unknown : Field
        data object Unsupported : Field
        data class Known(val value: Value) : Field
    }

    enum class Key(val wire: String) {
        INCOMING_CALL("INCOMING_CALL"),
        CHATS_INVITE("CHATS_INVITE"),
        SEARCH_BY_PHONE("SEARCH_BY_PHONE"),
        PHONE_NUMBER_PRIVACY("PHONE_NUMBER_PRIVACY"),
        HIDDEN("HIDDEN"),
        SHOW_READ_MARK("SHOW_READ_MARK"),
        CONTENT_LEVEL_ACCESS("CONTENT_LEVEL_ACCESS"),
        SAFE_MODE("SAFE_MODE"),
        SAFE_MODE_NO_PIN("SAFE_MODE_NO_PIN"),
        PUSH_DETAILS("PUSH_DETAILS"),
        CHATS_PUSH_NOTIFICATION("CHATS_PUSH_NOTIFICATION"),
        M_CALL_PUSH_NOTIFICATION("M_CALL_PUSH_NOTIFICATION"),
        PUSH_NEW_CONTACTS("PUSH_NEW_CONTACTS"),
        PUSH_SOUND("PUSH_SOUND"),
        CHATS_PUSH_SOUND("CHATS_PUSH_SOUND"),
        ALT_KEYBOARD("ALT_KEYBOARD"),
        UNSAFE_FILES("UNSAFE_FILES"),
        AUDIO_TRANSCRIPTION_ENABLED("AUDIO_TRANSCRIPTION_ENABLED");

        val experimental: Boolean
            get() = this in setOf(SHOW_READ_MARK, ALT_KEYBOARD, UNSAFE_FILES, AUDIO_TRANSCRIPTION_ENABLED)

        internal val lockedBySafeMode: Boolean
            get() = this in setOf(INCOMING_CALL, CHATS_INVITE, SEARCH_BY_PHONE, CONTENT_LEVEL_ACCESS)

        internal val compoundOnly: Boolean
            get() = this in setOf(SAFE_MODE, SAFE_MODE_NO_PIN, PUSH_SOUND, CHATS_PUSH_SOUND)

        fun accepts(value: Value): Boolean = when (this) {
            INCOMING_CALL, CHATS_INVITE, SEARCH_BY_PHONE ->
                value is Value.Who && value.value != Audience.NOBODY
            PHONE_NUMBER_PRIVACY -> value is Value.Who
            CHATS_PUSH_NOTIFICATION, M_CALL_PUSH_NOTIFICATION -> value is Value.Push
            PUSH_SOUND, CHATS_PUSH_SOUND -> value is Value.AlertSound
            else -> value is Value.Flag
        }

        internal fun decode(raw: Any?): Field {
            val value = when (this) {
                INCOMING_CALL, CHATS_INVITE, SEARCH_BY_PHONE, PHONE_NUMBER_PRIVACY ->
                    Audience.entries.firstOrNull { it.wire == raw }?.let { Value.Who(it) }
                CHATS_PUSH_NOTIFICATION, M_CALL_PUSH_NOTIFICATION ->
                    Delivery.entries.firstOrNull { it.wire == raw }?.let { Value.Push(it) }
                PUSH_SOUND, CHATS_PUSH_SOUND ->
                    Sound.entries.firstOrNull { it.wire == raw }?.let { Value.AlertSound(it) }
                else -> (raw as? Boolean)?.let { Value.Flag(it) }
            }
            return if (value != null && accepts(value)) Field.Known(value) else Field.Unsupported
        }
    }

    enum class Failure {
        UNSUPPORTED_SETTING, INVALID_CHOICE, CONFIRMATION_REQUIRED,
        SAFE_MODE_ACTIVE_OR_UNKNOWN, STALE_OPERATION, UNCONFIRMED
    }

    class PolicyException(val reason: Failure) : IllegalStateException(reason.name)

    class Mutation internal constructor(
        internal val scope: Scope,
        internal val revision: UUID,
        internal val expected: Map<Key, Value>
    ) {
        fun payload(): JSONObject {
            val user = JSONObject()
            expected.forEach { (key, value) -> user.put(key.wire, value.wire()) }
            return JSONObject().put("settings", JSONObject().put("user", user))
        }
    }

    private val fields = mutableMapOf<Key, Field>()
    private var revision = UUID.randomUUID()

    init { login.optJSONObject("config")?.optJSONObject("user")?.let { merge(it) } }

    fun field(key: Key): Field = fields[key] ?: Field.Unknown

    /** Missing fields stay unknown; omitted fields in a push are not overwritten. */
    fun applyNotification(payload: JSONObject, current: Scope): Boolean {
        if (current != scope) return false
        val config = payload.optJSONObject("config")
        val user = if (config != null) config.optJSONObject("user") else payload.optJSONObject("user")
        if (user == null || !merge(user)) return false
        revision = UUID.randomUUID()
        return true
    }

    fun makeChange(key: Key, value: Value, confirmed: Boolean = false): Mutation {
        if (key.compoundOnly || !key.accepts(value)) fail(Failure.INVALID_CHOICE)
        if (key.lockedBySafeMode && field(Key.SAFE_MODE) != Field.Known(Value.Flag(false))) {
            fail(Failure.SAFE_MODE_ACTIVE_OR_UNKNOWN)
        }
        val warning = key.experimental || (key == Key.HIDDEN && value == Value.Flag(true))
        return plan(mapOf(key to value), warning, confirmed)
    }

    fun makeSafeMode(enabled: Boolean, confirmed: Boolean): Mutation {
        val expected = if (enabled) mapOf(
            Key.INCOMING_CALL to Value.Who(Audience.CONTACTS),
            Key.SEARCH_BY_PHONE to Value.Who(Audience.CONTACTS),
            Key.CHATS_INVITE to Value.Who(Audience.CONTACTS),
            Key.CONTENT_LEVEL_ACCESS to Value.Flag(true),
            Key.SAFE_MODE to Value.Flag(true),
            Key.SAFE_MODE_NO_PIN to Value.Flag(true)
        ) else mapOf(
            Key.SAFE_MODE to Value.Flag(false),
            Key.SAFE_MODE_NO_PIN to Value.Flag(false)
        )
        return plan(expected, true, confirmed)
    }

    fun makeSounds(sound: Sound, confirmed: Boolean): Mutation =
        plan(mapOf(Key.PUSH_SOUND to Value.AlertSound(sound),
                   Key.CHATS_PUSH_SOUND to Value.AlertSound(sound)), true, confirmed)

    // Adapter must serialize writes and pass the current session scope after await.
    // On a stale operation refresh the authoritative configuration; never show success.
    fun acceptAcknowledgement(response: JSONObject, mutation: Mutation, current: Scope) {
        if (!isCurrent(mutation, current)) fail(Failure.STALE_OPERATION)
        val user = response.optJSONObject("user")
        if (user == null || !mutation.expected.all { (key, value) ->
                user.has(key.wire) && key.decode(user.opt(key.wire)) == Field.Known(value)
            }) {
            invalidate(mutation)
            fail(Failure.UNCONFIRMED)
        }
        merge(user)
        revision = UUID.randomUUID()
    }

    fun markUnconfirmed(mutation: Mutation, current: Scope): Boolean {
        if (!isCurrent(mutation, current)) return false
        invalidate(mutation)
        return true
    }

    private fun isCurrent(mutation: Mutation, current: Scope): Boolean =
        current == scope && mutation.scope == scope && mutation.revision == revision

    private fun plan(expected: Map<Key, Value>, needsConfirmation: Boolean, confirmed: Boolean): Mutation {
        expected.forEach { (key, value) ->
            if (!key.accepts(value)) fail(Failure.INVALID_CHOICE)
            if (field(key) !is Field.Known) fail(Failure.UNSUPPORTED_SETTING)
        }
        if (needsConfirmation && !confirmed) fail(Failure.CONFIRMATION_REQUIRED)
        return Mutation(scope, revision, expected.toMap())
    }

    private fun merge(user: JSONObject): Boolean {
        var changed = false
        for (key in Key.entries) {
            if (!user.has(key.wire)) continue
            fields[key] = key.decode(user.opt(key.wire))
            changed = true
        }
        return changed
    }

    private fun invalidate(mutation: Mutation) {
        mutation.expected.keys.forEach { fields[it] = Field.Unknown }
        revision = UUID.randomUUID()
    }

    private fun fail(reason: Failure): Nothing = throw PolicyException(reason)
}
