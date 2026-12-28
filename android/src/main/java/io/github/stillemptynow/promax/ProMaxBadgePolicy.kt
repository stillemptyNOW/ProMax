package io.github.stillemptynow.promax

import java.util.UUID
import java.util.Base64

/** Independent ProMax service boundary: never serializes a MAX owner, scope, token or contact. */
internal object BadgeAuthTranscript {
    const val audience = "promax.badge.local-v1"
    fun identity(value:String) = value.matches(Regex("pm_[0-9a-f]{32}"))
    fun encoded(value:String, size:Int):Boolean = runCatching {
        val raw = Base64.getUrlDecoder().decode(value)
        raw.size == size && Base64.getUrlEncoder().withoutPadding().encodeToString(raw) == value
    }.getOrDefault(false)
    fun bytes(purpose:String, identity:String?, publicKey:String, challenge:String):ByteArray {
        require(purpose in setOf("register","login","delete"))
        require(if (purpose == "register") identity == null else identity != null && this.identity(identity))
        require(encoded(publicKey,65) && Base64.getUrlDecoder().decode(publicKey)[0] == 4.toByte())
        require(encoded(challenge,32))
        return "ProMax-Auth-v1\n$audience\n$purpose\n${identity ?: "-"}\n$publicKey\n$challenge".toByteArray(Charsets.US_ASCII)
    }
}

/** Leases are in RAM only; an authenticated transport adapter is deliberately not installed. */
internal class ProMaxBadgePolicy(private val now:()->Long) {
    enum class Action { AUTH, CONSENT, LOOKUP }
    class Admission internal constructor(val nonce:UUID, val started:Long,val action:Action,val identity:String?)
    data class Display(val optedIn:Boolean=false, val ownConfirmed:Boolean=false, val relatedOwner:String?=null)
    private var policy:AccountScopePolicy? = null
    private var scope:AccountScopePolicy.Scope? = null
    private var optedIn = false
    private var ownUntil = 0L
    private var relatedUntil = 0L
    private var relatedOwner:String? = null
    private var current:Admission? = null
    private var serviceIdentity:String? = null
    private var sessionUntil=0L
    private fun sessionValid()=serviceIdentity!=null && now() in (sessionUntil-900_000) until sessionUntil
    private fun admitted():Boolean = scope?.let { policy?.admitsNetwork(it) } == true
    fun bind(policy:AccountScopePolicy, scope:AccountScopePolicy.Scope) {
        clear()
        require(policy.admitsNetwork(scope))
        this.policy=policy; this.scope=scope
    }
    fun clear() { policy=null; scope=null; revoke() }
    fun revoke() { optedIn=false; ownUntil=0; relatedUntil=0; relatedOwner=null; current=null; serviceIdentity=null; sessionUntil=0 }
    fun consent(enabled:Boolean) { revoke(); if (enabled && admitted()) optedIn=true }
    fun begin(action:Action, identity:String?=null):Admission? {
        if (identity!=null && !BadgeAuthTranscript.identity(identity)) return null
        if (action==Action.LOOKUP && (identity==null || identity==serviceIdentity)) return null
        if (action==Action.CONSENT && identity!=null) return null
        if (!optedIn || !admitted() || (action!=Action.AUTH && !sessionValid())) return null
        if (action==Action.AUTH) { serviceIdentity=null; sessionUntil=0; ownUntil=0; relatedUntil=0; relatedOwner=null }
        if (action==Action.CONSENT) ownUntil=0
        if (action==Action.LOOKUP) { relatedUntil=0; relatedOwner=null }
        return Admission(UUID.randomUUID(),now(),action,identity).also { current=it }
    }
    private fun accept(ticket:Admission, action:Action):Long? {
        if (current != ticket || ticket.action!=action) return null
        current=null
        val t=now()
        if (!optedIn || !admitted() || ticket.started < 0 || ticket.started > Long.MAX_VALUE-30_000 || t < ticket.started || t-ticket.started>=30_000) return null
        return ticket.started + 30_000
    }
    fun acceptedSession(ticket:Admission, identity:String, session:String, ttl:Int, scope:String):Boolean {
        if (accept(ticket,Action.AUTH)==null || !BadgeAuthTranscript.identity(identity) || !BadgeAuthTranscript.encoded(session,32) || scope!="promax.badge.v1" || (ticket.identity!=null && ticket.identity!=identity) || ttl!=900 || ticket.started>Long.MAX_VALUE-900_000) return false
        serviceIdentity=identity; sessionUntil=ticket.started+900_000; return true
    }
    // Only the correlated consent 204 from an independently authenticated ProMax session may call this.
    fun acceptedConsent(ticket:Admission):Boolean {
        ownUntil=accept(ticket,Action.CONSENT)?.takeIf { sessionValid() } ?: return false
        return true
    }
    // Only a correlated authorized relationship lookup, exact owner from explicit user relationship UI.
    fun acceptedLookup(ticket:Admission, owner:String, kind:String, color:String, maxMappingVerified:Boolean, ttl:Int):Boolean {
        val expires=accept(ticket,Action.LOOKUP)?.takeIf { sessionValid() } ?: return false
        if (!BadgeAuthTranscript.identity(owner) || owner==serviceIdentity || owner!=ticket.identity || kind!="promax-fox" || color!="white" || maxMappingVerified || ttl!=30) return false
        relatedOwner=owner; relatedUntil=expires
        return true
    }
    fun failed(ticket:Admission) { if (current==ticket) revoke() }
    fun display(online:Boolean):Display {
        if (!online || !admitted()) { revoke(); return Display() }
        val t=now()
        if (!sessionValid()) return Display(optedIn)
        return Display(optedIn, optedIn && ownUntil>t && t>=ownUntil-30_000,
            relatedOwner?.takeIf { optedIn && relatedUntil>t && t>=relatedUntil-30_000 })
    }
}
