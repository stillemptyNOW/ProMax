package io.github.stillemptynow.promax

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class MaxServerPrivacyTest {
    private val scope = MaxServerPrivacy.Scope(1L, 1)
    private val stale = MaxServerPrivacy.Scope(1L, 2)

    private fun user(vararg values: Pair<String, Any>): JSONObject = JSONObject().apply {
        values.forEach { (key, value) -> put(key, value) }
    }

    private fun snapshot(vararg values: Pair<String, Any>) =
        MaxServerPrivacy(scope, JSONObject().put("config", JSONObject().put("user", user(*values))))

    private fun payload(mutation: MaxServerPrivacy.Mutation): JSONObject =
        mutation.payload().getJSONObject("settings").getJSONObject("user")

    @Test fun missingUnknownAndInvalidBooleanDoNotBecomeDefaults() {
        val state = snapshot("INCOMING_CALL" to "NOBODY", "HIDDEN" to 1,
                             "SHOW_READ_MARK" to false, "PHONE_NUMBER_PRIVACY" to "FUTURE",
                             "UNKNOWN_EXPERIMENT" to true)
        assertEquals(MaxServerPrivacy.Field.Unsupported, state.field(MaxServerPrivacy.Key.INCOMING_CALL))
        assertEquals(MaxServerPrivacy.Field.Unsupported, state.field(MaxServerPrivacy.Key.HIDDEN))
        assertEquals(MaxServerPrivacy.Field.Known(MaxServerPrivacy.Value.Flag(false)), state.field(MaxServerPrivacy.Key.SHOW_READ_MARK))
        assertEquals(MaxServerPrivacy.Field.Unknown, state.field(MaxServerPrivacy.Key.CHATS_INVITE))
        assertThrows(MaxServerPrivacy.PolicyException::class.java) {
            state.makeChange(MaxServerPrivacy.Key.PHONE_NUMBER_PRIVACY, MaxServerPrivacy.Value.Who(MaxServerPrivacy.Audience.CONTACTS))
        }
    }

    @Test fun partialPayloadRequiresExactAckAndIsNotOptimistic() {
        val state = snapshot("SAFE_MODE" to false, "INCOMING_CALL" to "ALL",
                             "PHONE_NUMBER_PRIVACY" to "NOBODY", "UNKNOWN_EXPERIMENT" to true)
        val mutation = state.makeChange(MaxServerPrivacy.Key.INCOMING_CALL,
                                        MaxServerPrivacy.Value.Who(MaxServerPrivacy.Audience.CONTACTS))
        val exact = payload(mutation)
        assertEquals(setOf("INCOMING_CALL"), exact.keys().asSequence().toSet())
        assertEquals("CONTACTS", exact.getString("INCOMING_CALL"))
        assertEquals(MaxServerPrivacy.Field.Known(MaxServerPrivacy.Value.Who(MaxServerPrivacy.Audience.ALL)), state.field(MaxServerPrivacy.Key.INCOMING_CALL))
        state.acceptAcknowledgement(JSONObject().put("user", exact), mutation, scope)
        assertEquals(MaxServerPrivacy.Field.Known(MaxServerPrivacy.Value.Who(MaxServerPrivacy.Audience.CONTACTS)), state.field(MaxServerPrivacy.Key.INCOMING_CALL))
        assertEquals(MaxServerPrivacy.Field.Known(MaxServerPrivacy.Value.Who(MaxServerPrivacy.Audience.NOBODY)), state.field(MaxServerPrivacy.Key.PHONE_NUMBER_PRIVACY))
        assertThrows(MaxServerPrivacy.PolicyException::class.java) {
            state.acceptAcknowledgement(JSONObject().put("user",exact), mutation, scope)
        }
        assertThrows(MaxServerPrivacy.PolicyException::class.java) {
            state.makeChange(MaxServerPrivacy.Key.INCOMING_CALL, MaxServerPrivacy.Value.Who(MaxServerPrivacy.Audience.NOBODY))
        }
    }

    @Test fun mismatchAndTimeoutBecomeUnknown() {
        val state = snapshot("HIDDEN" to false, "PUSH_DETAILS" to true)
        val change = state.makeChange(MaxServerPrivacy.Key.HIDDEN, MaxServerPrivacy.Value.Flag(true), true)
        assertThrows(MaxServerPrivacy.PolicyException::class.java) {
            state.acceptAcknowledgement(JSONObject().put("user",user("HIDDEN" to true)), change, stale)
        }
        assertEquals(MaxServerPrivacy.Field.Known(MaxServerPrivacy.Value.Flag(false)), state.field(MaxServerPrivacy.Key.HIDDEN))
        assertThrows(MaxServerPrivacy.PolicyException::class.java) {
            state.acceptAcknowledgement(JSONObject().put("user", user("HIDDEN" to false)), change, scope)
        }
        assertEquals(MaxServerPrivacy.Field.Unknown, state.field(MaxServerPrivacy.Key.HIDDEN))
        assertTrue(state.applyNotification(JSONObject().put("user",user("HIDDEN" to true)), scope))
        val next = state.makeChange(MaxServerPrivacy.Key.PUSH_DETAILS, MaxServerPrivacy.Value.Flag(false))
        assertTrue(state.markUnconfirmed(next,scope))
        assertEquals(MaxServerPrivacy.Field.Unknown, state.field(MaxServerPrivacy.Key.PUSH_DETAILS))
        assertFalse(state.applyNotification(JSONObject().put("user",user("PUSH_DETAILS" to true)), stale))
        assertTrue(state.applyNotification(JSONObject().put("config", JSONObject().put("user",user("HIDDEN" to "future"))), scope))
        assertEquals(MaxServerPrivacy.Field.Unsupported, state.field(MaxServerPrivacy.Key.HIDDEN))
    }

    @Test fun safeModeCannotBeBypassedAndDisablingDoesNotRelaxOtherFields() {
        val state = snapshot("SAFE_MODE" to false, "SAFE_MODE_NO_PIN" to false,
                             "INCOMING_CALL" to "ALL", "CHATS_INVITE" to "ALL",
                             "SEARCH_BY_PHONE" to "ALL", "CONTENT_LEVEL_ACCESS" to false)
        assertThrows(MaxServerPrivacy.PolicyException::class.java) { state.makeSafeMode(true,false) }
        val enable = state.makeSafeMode(true,true)
        val enableFields = payload(enable)
        assertEquals(6, enableFields.length())
        state.acceptAcknowledgement(JSONObject().put("user",enableFields),enable,scope)
        assertThrows(MaxServerPrivacy.PolicyException::class.java) {
            state.makeChange(MaxServerPrivacy.Key.INCOMING_CALL,MaxServerPrivacy.Value.Who(MaxServerPrivacy.Audience.ALL))
        }
        val disable = state.makeSafeMode(false,true)
        val disableFields = payload(disable)
        assertEquals(setOf("SAFE_MODE","SAFE_MODE_NO_PIN"),disableFields.keys().asSequence().toSet())
        state.acceptAcknowledgement(JSONObject().put("user",disableFields),disable,scope)
        assertEquals(MaxServerPrivacy.Field.Known(MaxServerPrivacy.Value.Who(MaxServerPrivacy.Audience.CONTACTS)), state.field(MaxServerPrivacy.Key.INCOMING_CALL))
        assertEquals(MaxServerPrivacy.Field.Known(MaxServerPrivacy.Value.Flag(true)),state.field(MaxServerPrivacy.Key.CONTENT_LEVEL_ACCESS))
    }

    @Test fun experimentalAndCompoundValuesRequireConsent() {
        val state = snapshot("SHOW_READ_MARK" to true,"HIDDEN" to false, "PUSH_SOUND" to "oki.aiff","CHATS_PUSH_SOUND" to "")
        assertTrue(MaxServerPrivacy.Key.SHOW_READ_MARK.experimental)
        assertThrows(MaxServerPrivacy.PolicyException::class.java) {
            state.makeChange(MaxServerPrivacy.Key.SHOW_READ_MARK,MaxServerPrivacy.Value.Flag(false))
        }
        state.makeChange(MaxServerPrivacy.Key.SHOW_READ_MARK,MaxServerPrivacy.Value.Flag(false),true)
        assertThrows(MaxServerPrivacy.PolicyException::class.java) {
            state.makeChange(MaxServerPrivacy.Key.ALT_KEYBOARD,MaxServerPrivacy.Value.Flag(true),true)
        }
        assertThrows(MaxServerPrivacy.PolicyException::class.java) {
            state.makeChange(MaxServerPrivacy.Key.HIDDEN,MaxServerPrivacy.Value.Flag(true))
        }
        assertThrows(MaxServerPrivacy.PolicyException::class.java) { state.makeSounds(MaxServerPrivacy.Sound.SILENT,false) }
        val sounds = state.makeSounds(MaxServerPrivacy.Sound.SILENT,true)
        assertEquals("",payload(sounds).getString("PUSH_SOUND"))
        assertEquals("",payload(sounds).getString("CHATS_PUSH_SOUND"))
    }
}
