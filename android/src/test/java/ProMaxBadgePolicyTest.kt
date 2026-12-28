package io.github.stillemptynow.promax

import org.junit.Assert.*
import org.junit.Test
import java.util.Base64

class ProMaxBadgePolicyTest {
    private val own="pm_"+"1".repeat(32)
    private val peer="pm_"+"2".repeat(32)
    private val session="A".repeat(43)
    private var now=100L
    private val badge=ProMaxBadgePolicy { now }
    private fun scope(policy:AccountScopePolicy, id:Long):AccountScopePolicy.Scope {
        val attempt=policy.begin(if (id in policy.knownAccounts) AccountScopePolicy.LoginKind.Resume(id) else AccountScopePolicy.LoginKind.Add)!!
        return policy.activate(policy.validate(attempt,id)!!,id)!!
    }
    private fun bind(policy:AccountScopePolicy=AccountScopePolicy(emptySet()))=policy.also { badge.bind(it,scope(it,901)) }
    private fun auth() { badge.consent(true); assertTrue(badge.acceptedSession(badge.begin(ProMaxBadgePolicy.Action.AUTH)!!,own,session,900,"promax.badge.v1")) }
    private fun verified() {
        auth(); assertTrue(badge.acceptedConsent(badge.begin(ProMaxBadgePolicy.Action.CONSENT)!!))
        assertTrue(badge.acceptedLookup(badge.begin(ProMaxBadgePolicy.Action.LOOKUP,peer)!!,peer,"promax-fox","white",false,30))
    }
    @Test fun noConsentNoAuthOrBadge() { bind(); assertNull(badge.begin(ProMaxBadgePolicy.Action.AUTH)); assertEquals(ProMaxBadgePolicy.Display(),badge.display(true)) }
    @Test fun optInAloneNeverVerifies() { bind(); badge.consent(true); assertTrue(badge.display(true).optedIn); assertFalse(badge.display(true).ownConfirmed); assertNull(badge.begin(ProMaxBadgePolicy.Action.LOOKUP,peer)) }
    @Test fun exactLeasesShowOnlyUntilRequestDeadline() { bind(); auth(); val request=badge.begin(ProMaxBadgePolicy.Action.CONSENT)!!; now+=29_999; assertTrue(badge.acceptedConsent(request)); assertTrue(badge.display(true).ownConfirmed); now++; assertFalse(badge.display(true).ownConfirmed) }
    @Test fun relationshipAndOwnAreDistinct() { bind(); verified(); assertTrue(badge.display(true).ownConfirmed); assertEquals(peer,badge.display(true).relatedOwner); assertNull(badge.begin(ProMaxBadgePolicy.Action.LOOKUP,own)) }
    @Test fun revokeClearsAllAndBlocksStaleResponse() { bind(); verified(); val pending=badge.begin(ProMaxBadgePolicy.Action.CONSENT)!!; badge.consent(false); assertFalse(badge.acceptedConsent(pending)); assertEquals(ProMaxBadgePolicy.Display(),badge.display(true)) }
    @Test fun offlineCannotResurrectLease() { bind(); verified(); assertEquals(ProMaxBadgePolicy.Display(),badge.display(false)); assertEquals(ProMaxBadgePolicy.Display(),badge.display(true)) }
    @Test fun staleAccountAToBToARejected() { val policy=bind(); verified(); val pending=badge.begin(ProMaxBadgePolicy.Action.CONSENT)!!; badge.bind(policy,scope(policy,902)); badge.bind(policy,scope(policy,901)); auth(); assertFalse(badge.acceptedConsent(pending)); assertFalse(badge.display(true).ownConfirmed) }
    @Test fun deactivationAndOfflineScopeFailClosed() { val policy=bind(); verified(); policy.deactivate(); assertEquals(ProMaxBadgePolicy.Display(),badge.display(true)); val offline=policy.activateLocallyAuthenticatedOfflineCache(policy.beginOfflineCache(901)!!)!!; assertTrue(runCatching { badge.bind(policy,offline) }.isFailure); assertFalse(badge.display(true).ownConfirmed) }
    @Test fun invalidLeaseResponseNeverRenders() { bind(); auth(); for ((kind,color,mapped) in listOf(Triple("other","white",false),Triple("promax-fox","blue",false),Triple("promax-fox","white",true))) { val ticket=badge.begin(ProMaxBadgePolicy.Action.LOOKUP,peer)!!; assertFalse(badge.acceptedLookup(ticket,peer,kind,color,mapped,30)); assertNull(badge.display(true).relatedOwner) }; assertNull(badge.begin(ProMaxBadgePolicy.Action.LOOKUP,"902")) }
    @Test fun responseMustMatchExplicitRelationshipAndTtl() { bind(); auth(); val ticket=badge.begin(ProMaxBadgePolicy.Action.LOOKUP,peer)!!; assertFalse(badge.acceptedLookup(ticket,"pm_"+"3".repeat(32),"promax-fox","white",false,30)); assertNull(badge.display(true).relatedOwner); assertFalse(badge.acceptedLookup(badge.begin(ProMaxBadgePolicy.Action.LOOKUP,peer)!!,peer,"promax-fox","white",false,31)) }
    @Test fun staleAndDuplicateCompletionRejected() { bind(); auth(); val first=badge.begin(ProMaxBadgePolicy.Action.CONSENT)!!; val second=badge.begin(ProMaxBadgePolicy.Action.CONSENT)!!; assertFalse(badge.acceptedConsent(first)); assertTrue(badge.acceptedConsent(second)); assertFalse(badge.acceptedConsent(second)); assertTrue(badge.display(true).ownConfirmed) }
    @Test fun wrongAuthIdentityAndSessionExpiry() { bind(); badge.consent(true); assertFalse(badge.acceptedSession(badge.begin(ProMaxBadgePolicy.Action.AUTH,peer)!!,own,session,900,"promax.badge.v1")); assertNull(badge.begin(ProMaxBadgePolicy.Action.CONSENT)); verified(); now=900_100; assertNull(badge.begin(ProMaxBadgePolicy.Action.LOOKUP,peer)); assertNull(badge.display(true).relatedOwner) }
    @Test fun malformedSeparateSessionNeverAdmitted() { bind(); badge.consent(true); assertFalse(badge.acceptedSession(badge.begin(ProMaxBadgePolicy.Action.AUTH)!!,own,"bad",900,"promax.badge.v1")); assertNull(badge.begin(ProMaxBadgePolicy.Action.CONSENT)); assertFalse(badge.acceptedSession(badge.begin(ProMaxBadgePolicy.Action.AUTH)!!,own,session,900,"wrong")); assertNull(badge.begin(ProMaxBadgePolicy.Action.LOOKUP,peer)) }
    @Test fun clockRollbackAndFailureHideBadge() { bind(); verified(); now--; assertFalse(badge.display(true).ownConfirmed); now++; val t=badge.begin(ProMaxBadgePolicy.Action.CONSENT)!!; badge.failed(t); assertEquals(ProMaxBadgePolicy.Display(),badge.display(true)) }
    @Test fun transcriptExactlyMatchesV1AndRejectsNoncanonicalFields() { val enc=Base64.getUrlEncoder().withoutPadding(); val pub=enc.encodeToString(byteArrayOf(4)+ByteArray(64)); val challenge=enc.encodeToString(ByteArray(32)); assertEquals("ProMax-Auth-v1\npromax.badge.local-v1\nregister\n-\n$pub\n$challenge", BadgeAuthTranscript.bytes("register",null,pub,challenge).decodeToString()); assertTrue(runCatching { BadgeAuthTranscript.bytes("login","902",pub,challenge) }.isFailure); assertTrue(runCatching { BadgeAuthTranscript.bytes("register",null,pub+"=",challenge) }.isFailure); assertTrue(runCatching { BadgeAuthTranscript.bytes("other",null,pub,challenge) }.isFailure) }
}
