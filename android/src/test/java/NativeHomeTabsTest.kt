package io.github.stillemptynow.promax

import org.junit.Assert.*
import org.junit.Test

class NativeHomeTabsTest {
    private val base = listOf(0,1,2,3)

    @Test fun defaultsAndCorruptStorageNeverLoseADestination() {
        for (invalid in listOf(null,"","settings","chats,chats,calls,settings","chats,people,calls,settings",
                               "chats,contacts,calls,settings,calls","chats,contacts,calls, settings")) {
            assertEquals(base,NativeHomeTabs.restore(invalid))
        }
        assertEquals("chats,contacts,calls,settings",NativeHomeTabs.encode(listOf(3,3,2)))
    }
    @Test fun everyReorderRoundTripsAndKeepsDestinationIds() {
        var count=0
        for (a in base) for (b in base-a) for (c in base-a-b) {
            val order=listOf(a,b,c,(base-a-b-c).single())
            assertEquals(order,NativeHomeTabs.restore(NativeHomeTabs.encode(order)))
            for (index in order.indices) for (step in listOf(-1,1)) {
                val moved=NativeHomeTabs.move(order,index,step)
                assertEquals(base,moved.sorted())
                if (index+step in order.indices) assertEquals(order[index],moved[index+step]) else assertEquals(order,moved)
            }
            count++
        }
        assertEquals(24,count)
    }
    @Test fun invalidDirectionsAndSlotsDoNothing() {
        assertEquals(base,NativeHomeTabs.move(base,1,-2))
        assertEquals(base,NativeHomeTabs.move(base,4,-1))
        assertEquals(base,NativeHomeTabs.move(listOf(-1,0,1,3),0,1))
        assertEquals(base,NativeHomeTabs.move(base,Int.MAX_VALUE,1))
    }
    @Test fun initialsUseLiveNameWithoutInventingAccountData() {
        assertEquals("",settingsInitials(" "))
        assertEquals("АС",settingsInitials(" алекс   сергеев "))
        assertEquals("🦊А",settingsInitials("🦊 Алекс"))
    }
}
