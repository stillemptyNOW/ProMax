package io.github.stillemptynow.promax

import io.github.stillemptynow.promax.AccountScopePolicy.LoginKind
import org.json.JSONObject
import java.util.Base64
import java.util.UUID
import javax.crypto.SecretKey

// Serialized by MaxClient.busy. No persisted default selection or fallback account.
// The outer encrypted AtomicFile replaces the legacy document in a single commit.
internal class AccountSessions(
    private val read: () -> String,
    private val write: (String) -> Unit,
    private val barrier: (String) -> SessionResumeBarrier,
    private val key: (String, Boolean) -> SecretKey
) {
    class Choice(val owner: Long?, val slot: String)
    class Login(val choice: Choice?, val token: String?, internal val source: String,
                internal val policy: AccountScopePolicy, internal val attempt: AccountScopePolicy.Attempt)

    private fun entries(raw: String): JSONObject {
        val doc = JSONObject(raw)
        if (doc.length() == 0 || doc.length() == 1 && doc.opt("signedOut") == true) return JSONObject()
        require(doc.length() == 1)
        if (doc.has("token")) {
            require((doc.opt("token") as? String)?.isNotBlank() == true)
            return JSONObject()
        }
        val accounts = doc.getJSONObject("accounts")
        val slots = mutableSetOf<String>()
        for (id in accounts.keys()) {
            require(id.toLong() > 0 && id.toLong().toString() == id)
            val item = accounts.getJSONObject(id)
            val slot = item.opt("slot") as String
            require(UUID.fromString(slot).toString() == slot && slots.add(slot))
            require(item.length() == 2 && (item.opt("data") as String).isNotBlank())
        }
        return accounts
    }

    private fun available(raw: String): List<Choice> {
        val items = entries(raw)
        val all = if (JSONObject(raw).has("token")) listOf(Choice(null, "session"))
            else items.keys().asSequence().map { Choice(it.toLong(), items.getJSONObject(it).getString("slot")) }.toList()
        return all.filterNot { barrier(it.slot).blocked() }
    }

    fun choices() = available(read())

    fun begin(choice: Choice?): Login {
        val raw = read()
        val saved = available(raw)
        val policy = AccountScopePolicy(saved.mapNotNull { it.owner }.toSet())
        val kind = when {
            choice == null -> {
                check(saved.none { it.owner == null })
                LoginKind.Add
            }
            else -> {
                check(saved.any { it.owner == choice.owner && it.slot == choice.slot })
                choice.owner?.let { LoginKind.Resume(it) } ?: LoginKind.MigrateLegacy
            }
        }
        val attempt = checkNotNull(policy.begin(kind))
        val token = choice?.let {
            if (it.owner == null) JSONObject(raw).getString("token")
            else {
                val data = entries(raw).getJSONObject(it.owner.toString()).getString("data")
                val plain = Envelope.open(key(it.slot, false), Base64.getDecoder().decode(data))
                val record = JSONObject(plain.decodeToString())
                check(record.opt("id") == it.owner.toString())
                (record.opt("token") as String).also { value -> require(value.isNotBlank()) }
            }
        }
        return Login(choice, token, raw, policy, attempt)
    }

    private fun persist(items: JSONObject) {
        val next = JSONObject().put("accounts", items).toString()
        write(next)
        check(read() == next)
    }

    // Only called with the correlated, successful opcode 19 response.
    fun acceptLogin(login: Login, response: JSONObject, submitted: String, active: Long, current: () -> Boolean): Choice {
        check(current() && !response.hasWireError())
        check(submitted.isNotBlank() && (login.token == null || login.token == submitted))
        val profile = response.getJSONObject("profile")
        val contact = profile.getJSONObject("contact")
        check(!profile.hasWireError() && !contact.hasWireError())
        val owner = checkNotNull(contact.wireLong("id"))
        check(owner > 0L && (active == 0L || active == owner))
        val token = if (response.has("token")) response.opt("token") as String else submitted
        return commit(login, owner, token, current)
    }

    private fun commit(login: Login, owner: Long, token: String, current: () -> Boolean): Choice {
        require(token.isNotBlank())
        val verified = checkNotNull(login.policy.validate(login.attempt, owner))
        check(login.policy.tokenTarget(verified) == owner && current())
        val items = entries(login.source)
        val reuse = login.choice?.takeIf { it.owner == owner }
        val slot = reuse?.slot ?: UUID.randomUUID().toString()
        val payload = JSONObject().put("id", owner.toString()).put("token", token).toString().toByteArray()
        val data = Envelope.seal(key(slot, reuse == null), payload)
        check(Envelope.open(key(slot, false), data).contentEquals(payload))
        items.put(owner.toString(), JSONObject().put("slot", slot).put("data", Base64.getEncoder().encodeToString(data)))
        check(read() == login.source && login.choice?.let { !barrier(it.slot).blocked() } != false && current())
        persist(items)
        check(current() && login.policy.activate(verified, owner) != null)
        return Choice(owner, slot)
    }

    fun forget(choice: Choice): SessionLogoutGate.Result {
        val mark = barrier(choice.slot)
        return SessionLogoutGate.eraseWithBarrier(mark::block) {
            val raw = read()
            val items = entries(raw)
            if (choice.owner == null) check(JSONObject(raw).has("token") || items.length() == 0)
            else {
                val id = choice.owner.toString()
                check(!JSONObject(raw).has("token"))
                if (items.has(id)) check(items.getJSONObject(id).getString("slot") == choice.slot)
                items.remove(id)
            }
            persist(items)
        }
    }
}
