package io.github.stillemptynow.promax

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey

class AccountSessionsTest {
    @get:Rule val dir = TemporaryFolder()
    private var raw = "{}"
    private var failWrite = false
    private var unavailable = false
    private var ignoreWrite = false
    private val keys = mutableMapOf<String, SecretKey>()
    private fun barrier(slot: String) = SessionResumeBarrier(dir.root.toPath().resolve(slot))
    private fun launch() = AccountSessions({ raw }, {
        check(!failWrite)
        if (!ignoreWrite) raw = it
    }, ::barrier) { slot, create ->
        check(!unavailable)
        keys[slot] ?: run {
            check(create)
            KeyGenerator.getInstance("AES").apply { init(256) }.generateKey().also { keys[slot] = it }
        }
    }
    private fun response(id: Any) = JSONObject().put("profile", JSONObject().put("contact", JSONObject().put("id", id)))
    private fun AccountSessions.commit(login: AccountSessions.Login, id: Long, token: String, current: () -> Boolean) =
        acceptLogin(login, response(id).put("token", token), login.token ?: token, 0, current)
    private fun add(id: Long) = launch().run { commit(begin(null), id, "synthetic-$id") { true } }
    private fun rejects(block: () -> Unit) = assertTrue(runCatching(block).isFailure)

    @Test fun strictLoginResponseAndGeneration() {
        val a = add(1)
        val storage = launch()
        val initial = raw
        fun accept(result: JSONObject, active: Long = 0, valid: () -> Boolean = { true }) =
            storage.acceptLogin(storage.begin(a), result, "synthetic-1", active, valid)
        for (bad in listOf(true, "1", 1.5, JSONObject.NULL, -2, 0)) rejects { accept(response(bad)) }
        rejects { accept(response(1).put("error", false)) }
        rejects { accept(response(1).put("token", true)) }
        rejects { accept(response(1).put("token", "")) }
        rejects { accept(response(1), 2) }
        var checks = 0
        rejects { accept(response(1).put("token", "late")) { ++checks < 3 } }
        assertEquals(initial, raw)
        assertEquals(1L, accept(response(1), 1).owner)
        assertEquals("synthetic-1", storage.begin(a).token)
    }

    @Test fun explicitChoiceAndReconnect() {
        val a = add(1)
        val b = add(2)
        assertNotEquals(a.slot, b.slot)
        assertEquals(2, keys.size)
        assertFalse(raw.contains("synthetic"))
        val next = launch()
        assertEquals(setOf(1L, 2L), next.choices().map { it.owner }.toSet())
        assertNull(next.begin(null).token)
        assertEquals("synthetic-2", next.begin(b).token)
        next.commit(next.begin(b), 2, "rotated") { true }
        assertEquals("rotated", launch().begin(b).token)
        assertEquals("synthetic-1", launch().begin(a).token)
    }

    @Test fun identityMismatchDuplicateAndStaleCallback() {
        val a = add(1)
        val client = launch()
        val original = raw
        val attempt = client.begin(a)
        rejects { client.commit(attempt, 2, "wrong") { true } }
        rejects { client.commit(attempt, 1, "again") { true } }
        rejects { add(1) }
        rejects { add(0) }
        rejects { client.commit(client.begin(a), 1, "late") { false } }
        assertEquals(original, raw)
        val old = client.begin(a)
        add(2)
        rejects { client.commit(old, 1, "late") { true } }
        assertEquals(2, client.choices().size)
    }

    @Test fun failedLegacyMigrationKeepsOnlyOldRecord() {
        val legacy = """{"token":"previous"}"""
        raw = legacy
        val client = launch()
        val saved = client.choices().single()
        assertNull(saved.owner)
        rejects { client.begin(null) }
        val attempt = client.begin(saved)
        assertEquals("previous", attempt.token)
        ignoreWrite = true
        rejects { client.commit(attempt, 7, "renewed") { true } }
        assertEquals(legacy, raw)
        ignoreWrite = false
        client.commit(client.begin(saved), 7, "renewed") { true }
        rejects { client.begin(saved) }
        assertEquals("renewed", launch().run { begin(choices().single()).token })
    }

    @Test fun markerSurvivesProcessAndIsScoped() {
        val a = add(1)
        val b = add(2)
        val old = launch().begin(a)
        failWrite = true
        assertEquals(SessionLogoutGate.Result.BLOCKED_NOT_ERASED, launch().forget(a))
        failWrite = false
        assertEquals(2L, launch().choices().single().owner)
        rejects { launch().begin(a) }
        rejects { launch().commit(old, 1, "late") { true } }
        assertEquals(SessionLogoutGate.Result.ERASED, launch().forget(a))
        assertEquals("synthetic-2", launch().begin(b).token)
        val replacement = add(1)
        assertNotEquals(a.slot, replacement.slot)
        assertNotEquals(SessionLogoutGate.Result.ERASED, launch().forget(a))
        assertEquals(2, launch().choices().size)
    }

    @Test fun logoutPreventsOldCallbackAndNoFallback() {
        val a = add(1)
        val old = launch().begin(a)
        assertEquals(SessionLogoutGate.Result.ERASED, launch().forget(a))
        assertTrue(launch().choices().isEmpty())
        rejects { launch().begin(a) }
        rejects { launch().commit(old, 1, "late") { true } }
        raw = """{"token":"previous"}"""
        barrier("session").block()
        assertTrue(launch().choices().isEmpty())
        rejects { launch().begin(AccountSessions.Choice(null,"session")) }
    }

    @Test fun keyFailureCorruptionAndCrossSlotCopy() {
        val a = add(1)
        val b = add(2)
        val original = raw
        unavailable = true
        rejects { launch().begin(a) }
        rejects { add(3) }
        assertEquals(original, raw)
        unavailable = false
        val doc = JSONObject(raw)
        val entries = doc.getJSONObject("accounts")
        entries.getJSONObject("1").put("data", entries.getJSONObject("2").getString("data"))
        raw = doc.toString()
        rejects { launch().begin(a) }
        assertEquals("synthetic-2", launch().begin(b).token)
        keys[a.slot] = keys.getValue(b.slot)
        rejects { launch().begin(a) }
        raw = """{"accounts":false}"""
        rejects { add(3) }
    }
}
