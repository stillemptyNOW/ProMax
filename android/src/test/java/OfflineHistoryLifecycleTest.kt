package io.github.stillemptynow.promax

import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class OfflineHistoryLifecycleTest {
    @get:Rule val folder = TemporaryFolder()
    private val policy = AccountScopePolicy(setOf(7L, 8L))
    private val life = OfflineHistoryLifecycle()
    private fun online(id: Long = 7L): AccountScopePolicy.Scope {
        val attempt = policy.begin(AccountScopePolicy.LoginKind.Resume(id))!!
        return policy.activate(policy.validate(attempt, id)!!, id)!!
    }
    private fun disk(id: Long = 7L) = HistoryPurgeDisk(folder.root.toPath(), id)
    private fun part(d: HistoryPurgeDisk, suffix: String) = d.base.resolveSibling("${d.base.fileName}$suffix")
    private fun rejects(block: () -> Unit) = assertThrows(IllegalStateException::class.java, block)

    @Test fun purgesOnlySelectedAccountAndAllAtomicRecoveryFiles() {
        val a = disk(); val b = disk(8)
        val closed = online()
        val t = life.capture(policy, closed)
        for (f in listOf(a,b)) for (s in listOf("",".bak",".new")) Files.write(part(f,s), byteArrayOf(1))
        var deletes = 0
        assertEquals(OfflineHistoryLifecycle.Purge.CLEARED, life.purge(t,a) { deletes++ })
        assertEquals(1, deletes)
        for (s in listOf("",".bak",".new")) {
            assertFalse(Files.exists(part(a,s))); assertTrue(Files.exists(part(b,s)))
        }
        rejects { life.access(t,a,true) { fail("old writer") } }
        rejects { life.access(life.capture(policy,closed),a,false) { fail("reopened old epoch") } }
        rejects { life.purge(t,a) { fail("old confirmation erased twice") } }
        val fresh = life.capture(policy,online())
        assertEquals(3, life.access(fresh,a,true) { 3 })
    }

    @Test fun missedKeyDeletionLeavesMarkerThroughRestartEvenIfAllFilesRemoved() {
        val d = disk()
        Files.write(d.base, byteArrayOf(1))
        val t = life.capture(policy,online())
        assertEquals(OfflineHistoryLifecycle.Purge.RETRY_KEY,life.purge(t,d) { error("test") })
        assertFalse(Files.exists(d.base))
        assertTrue(d.blocked())
        val restarted = OfflineHistoryLifecycle()
        val fresh = restarted.capture(policy,online())
        rejects { restarted.access(fresh,d,true) { fail("marker ignored") } }
        rejects { restarted.access(fresh,d,false) { fail("marker ignored") } }
        assertEquals(OfflineHistoryLifecycle.Purge.CLEARED,restarted.purge(fresh,d) {})
        assertFalse(d.blocked())
    }

    @Test fun retriesFailedFileRemovalWithoutReadingCiphertextAndAttemptsBothParts() {
        val d = disk()
        Files.write(d.base, byteArrayOf(0)) // Not even a valid envelope.
        val backup=Files.createDirectory(part(d,".bak"))
        val obstruction = Files.createFile(backup.resolve("obstruction"))
        val leftover=Files.createFile(part(d,".new"))
        val t = life.capture(policy,online())
        assertEquals(OfflineHistoryLifecycle.Purge.RETRY_KEY_AND_FILES,life.purge(t,d) { error("test") })
        assertFalse(Files.exists(leftover)); assertFalse(Files.exists(d.base))
        assertEquals(OfflineHistoryLifecycle.Purge.RETRY_FILES,life.purge(t,d) {})
        assertTrue(d.blocked()); Files.delete(obstruction)
        assertEquals(OfflineHistoryLifecycle.Purge.CLEARED,life.purge(t,d) {})
        assertFalse(d.blocked()); assertFalse(Files.exists(backup))
    }

    @Test fun markerFailureCannotBeMistakenForDurableClearOrNewAdmission() {
        val d = disk(); val marker = Files.createDirectory(part(d,".purging"))
        val t=life.capture(policy,online())
        assertEquals(OfflineHistoryLifecycle.Purge.BARRIER_UNAVAILABLE,life.purge(t,d) { fail("touched key") })
        Files.delete(marker) // Even if something fixes the path, in-process admission remains blocked.
        val fresh=life.capture(policy,online())
        rejects { life.access(fresh,d,false) { fail("forgot incomplete cleanup") } }
        assertEquals(OfflineHistoryLifecycle.Purge.CLEARED,life.purge(fresh,d) {})
    }

    @Test fun rejectsWrongIdentityChangedScopeAndOfflineWrite() {
        val d = disk(); val t=life.capture(policy,online())
        assertThrows(IllegalArgumentException::class.java) { life.purge(t,disk(8)) { fail("wrong owner") } }
        policy.deactivate()
        rejects { life.access(t,d,true) { fail("logged out") } }
        val offline = policy.activateLocallyAuthenticatedOfflineCache(policy.beginOfflineCache(7)!!)!!
        val cached = life.capture(policy,offline)
        assertEquals("read",life.access(cached,d,false) { "read" })
        rejects { life.access(cached,d,true) { fail("offline writer") } }
        rejects { life.access(cached,d,false) { policy.deactivate(); "stale result" } }
    }

    @Test fun inFlightWriteCompletesBeforePurgeAndQueuedOldWriteCannotResurrect() {
        val d=disk(); val t=life.capture(policy,online())
        val writing=CountDownLatch(1); val release=CountDownLatch(1); val clearing=CountDownLatch(1)
        val workers=Executors.newFixedThreadPool(2)
        try {
            val writer=workers.submit {
                life.access(t,d,true) {
                    writing.countDown()
                    check(release.await(5,TimeUnit.SECONDS))
                    Files.write(d.base,byteArrayOf(4))
                }
            }
            assertTrue(writing.await(5,TimeUnit.SECONDS))
            val purge=workers.submit<OfflineHistoryLifecycle.Purge> {
                clearing.countDown(); life.purge(t,d) {}
            }
            assertTrue(clearing.await(5,TimeUnit.SECONDS)); release.countDown()
            writer.get(5,TimeUnit.SECONDS)
            assertEquals(OfflineHistoryLifecycle.Purge.CLEARED,purge.get(5,TimeUnit.SECONDS))
            rejects { life.access(t,d,true) { Files.write(d.base,byteArrayOf(9)) } }
            assertFalse(Files.exists(d.base))
        } finally { release.countDown(); workers.shutdownNow() }
    }
}
