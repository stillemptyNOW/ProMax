package io.github.stillemptynow.promax

import java.util.Base64
import org.junit.Test
import org.junit.Assert.*

class PortableTransferTest {
    private fun link(json:String,prefix:String="native1.") =
        "https://proma-x.xyz/settings#" + prefix + Base64.getUrlEncoder().withoutPadding().encodeToString(json.toByteArray())

    private val sample = NativeSettingsPatch(true,false,true,NativeAppearance.dark)

    @Test fun nativeSettingsRoundTripAndPlatformPreview() {
        val encoded = NativeSettingsLink.encode(sample)
        assertEquals(sample,NativeSettingsLink.preview(encoded,true).patch)
        val android = NativeSettingsLink.preview(encoded,false)
        assertEquals(NativeSettingsPatch(true,false,true),android.patch)
        assertEquals(listOf("appearance"),android.skipped)
        val swiftFixture = link("""{"format":"ProMaxNativeSettings","settings":{"confirmFirst":false,"showGreeting":true},"version":1}""")
        assertEquals(NativeSettingsPatch(showGreeting=true,confirmFirst=false),NativeSettingsLink.preview(swiftFixture,false).patch)
    }

    @Test fun legacyPortableOnlySupportedSubset() {
        val legacy = link("""{"format":"ProMax","version":1,"settings":{"app_theme_mode":"light"}}""","v1.")
        assertEquals(NativeAppearance.light,NativeSettingsLink.preview(legacy,true).patch.appearance)
        assertThrows(Exception::class.java) { NativeSettingsLink.preview(legacy,false) }
        val unsupported = link("""{"format":"ProMax","version":1,"settings":{"app_theme_mode":"dark","promax_ghost_mode":true}}""","v1.")
        assertThrows(Exception::class.java) { NativeSettingsLink.preview(unsupported,true) }
    }

    @Test fun settingsRejectMalformedAndUnknownNoShortLinkFetch() {
        val malformed = listOf(
            """{"format":"ProMaxNativeSettings","version":1,"settings":{"showGreeting":1}}""",
            """{"format":"ProMaxNativeSettings","version":true,"settings":{"showGreeting":true}}""",
            """{"format":"ProMaxNativeSettings","version":2,"settings":{"showGreeting":true}}""",
            """{"format":"ProMaxNativeSettings","version":1,"settings":{"token":"TEST"}}""",
            """{"format":"ProMaxNativeSettings","version":1,"settings":{"accountId":"42"}}""",
            """{"format":"ProMaxNativeSettings","version":1,"settings":{"showGreeting":false,"showGreeting":true}}""",
            """{"format":"ProMaxNativeSettings","version":1,"settings":{"showGreeting":true},"deleted":[]}""",
            """{"format":"ProMaxNativeSettings","version":1,"settings":{"showGreeting":true}} extra""",
            """{"format":"ProMaxNativeSettings","version":1,"settings":{"showGreeting":true,}}"""
        )
        malformed.forEach { assertThrows(Exception::class.java) { NativeSettingsLink.preview(link(it),true) } }
        assertThrows(Exception::class.java) { NativeSettingsLink.preview(NativeSettingsLink.encode(sample).replace("proma-x.xyz","evil.example"),true) }
        assertThrows(Exception::class.java) { NativeSettingsLink.preview("https://proma-x.xyz/s#abcdefghijklmnopqrstuv",true) }
        assertThrows(Exception::class.java) { NativeSettingsLink.preview("a".repeat(NativeSettingsLink.MAX_LENGTH+1),true) }
    }

    @Test fun settingsRequireExactPositiveIntegerVersionToken() {
        data class VersionCase(val prefix:String, val format:String, val fields:String, val version:String,
                               val expected:NativeSettingsPatch)
        val cases = listOf(
            VersionCase("native1.","ProMaxNativeSettings","\"confirmFirst\":false","1",NativeSettingsPatch(confirmFirst=false)),
            VersionCase("native2.","ProMaxNativeSettings","\"appearance\":\"oled\"","2",NativeSettingsPatch(appearance=NativeAppearance.oled)),
            VersionCase("v1.","ProMax","\"app_theme_mode\":\"dark\"","1",NativeSettingsPatch(appearance=NativeAppearance.dark))
        )
        val accepted = mutableListOf<String>()
        for (c in cases) {
            fun preview(raw:String) = NativeSettingsLink.preview(link(
                """{"format":"${c.format}","settings":{${c.fields}},"version": $raw }""", c.prefix),true)
            assertEquals(c.expected,preview(c.version).patch)
            assertEquals(c.expected,preview("\t${c.version}\r\n").patch)
            // Decimal/exponent forms, including numbers adjacent to the
            // integer that round to it when converted to IEEE double.
            val bad = listOf("${c.version}.00000000000000001", "${c.version}.0", "${c.version}e0", "${c.version}E+0",
                "${c.version.toInt()-1}.99999999999999999", "0${c.version}", "-${c.version}", "\"${c.version}\"", "true", "null", "0",
                if (c.version == "1") "2" else "1")
            for (raw in bad) if (runCatching { preview(raw) }.isSuccess) accepted += "${c.prefix} accepted $raw"

            val root = """{"format":"${c.format}","settings":{${c.fields}}"""
            val duplicate = root + ",\"version\":${c.version},\"version\":${c.version}}"
            val escaped = root + ",\"version\":${c.version},\"ver\\u0073ion\":${c.version}}"
            val absent = root + "}"
            for (json in listOf(duplicate,escaped,absent)) {
                assertThrows(Exception::class.java) { NativeSettingsLink.preview(link(json,c.prefix),true) }
            }
        }
        assertTrue("Only raw integer versions are admitted: $accepted", accepted.isEmpty())
    }

    @Test fun settingsExportContainsOnlyFourExplicitPreferences() {
        for (theme in NativeAppearance.entries) {
            val patch = NativeSettingsPatch(true,false,true,theme)
            val encoded = NativeSettingsLink.encode(patch)
            val version = if (theme == NativeAppearance.oled) 2 else 1
            assertTrue(encoded.contains("#native$version."))
            val bytes = Base64.getUrlDecoder().decode(encoded.substringAfter("#native$version."))
            val document = org.json.JSONObject(String(bytes,Charsets.UTF_8))
            assertEquals(setOf("format","version","settings"),document.keys().asSequence().toSet())
            val settings = document.getJSONObject("settings")
            assertEquals(setOf("appearance","confirmCalls","confirmFirst","showGreeting"),settings.keys().asSequence().toSet())
            assertEquals(patch,NativeSettingsLink.preview(encoded,true).patch)
        }
        for (key in listOf("chatId","accountId","path","token","deleted","messages","wallpaper","tabLayout","gestures")) {
            val json = """{"format":"ProMaxNativeSettings","version":2,"settings":{"appearance":"oled","$key":"fixture"}}"""
            assertThrows(Exception::class.java) { NativeSettingsLink.preview(link(json,"native2."),true) }
        }
    }

    @Test fun oledLinkVersionAndPlatformCapabilities() {
        assertEquals(NativeAppearance.oled,NativeAppearance.restoreAndroid("oled"))
        assertEquals(NativeAppearance.dark,NativeAppearance.restoreAndroid("light"))
        assertEquals(NativeAppearance.dark,NativeAppearance.restoreAndroid(null))
        val patch = NativeSettingsPatch(showGreeting=true,appearance=NativeAppearance.oled)
        val encoded = NativeSettingsLink.encode(patch)
        assertTrue(encoded.contains("#native2."))
        assertEquals(patch,NativeSettingsLink.preview(encoded,NativeAppearance.androidSupported).patch)
        val skipped = NativeSettingsLink.preview(encoded,setOf(NativeAppearance.dark))
        assertEquals(NativeSettingsPatch(showGreeting=true),skipped.patch)
        assertEquals(listOf("appearance"),skipped.skipped)
        val dark = NativeSettingsLink.encode(NativeSettingsPatch(appearance=NativeAppearance.dark))
        assertTrue(dark.contains("#native1."))
        assertEquals(NativeAppearance.dark,NativeSettingsLink.preview(dark,NativeAppearance.androidSupported).patch.appearance)
        assertThrows(Exception::class.java) { NativeSettingsLink.preview(link("""{"format":"ProMaxNativeSettings","version":1,"settings":{"appearance":"oled"}}"""),true) }
        assertThrows(Exception::class.java) { NativeSettingsLink.preview(link("""{"format":"ProMaxNativeSettings","version":1,"settings":{"appearance":"oled"}}""","native2."),true) }
        assertThrows(Exception::class.java) { NativeSettingsLink.preview(link("""{"format":"ProMaxNativeSettings","version":2,"settings":{"appearance":"dark"}}""","native2."),true) }
        assertThrows(Exception::class.java) { NativeSettingsLink.preview(NativeSettingsLink.encode(NativeSettingsPatch(appearance=NativeAppearance.oled)),setOf(NativeAppearance.dark)) }
        val oldOLED = link("""{"format":"ProMax","version":1,"settings":{"app_theme_mode":"dark","app_amoled":true}}""","v1.")
        assertEquals(NativeAppearance.oled,NativeSettingsLink.preview(oldOLED,NativeAppearance.androidSupported).patch.appearance)
        val unsupported = link("""{"format":"ProMaxNativeSettings","version":1,"settings":{"appearance":"light","confirmFirst":false}}""")
        val review = NativeSettingsLink.preview(unsupported,NativeAppearance.androidSupported)
        assertEquals(listOf("appearance"),review.skipped)
        assertEquals(NativeSettingsPatch(confirmFirst=false),review.patch)
    }

    private fun row(id:String="10",account:String="42",text:String="test note",sender:String="100") =
        DeletedArchiveRecord(account,"-5",id,sender,"1730000000000",text)

    @Test fun deletedPayloadRejectsOwnRecordAtEveryCodecBoundary() {
        val incoming = DeletedArchivePayload("42",listOf(row()))
        val own = DeletedArchivePayload("42",listOf(row("11",sender="42")))
        val mixed = DeletedArchivePayload("42",incoming.messages + own.messages)

        // A structurally valid incoming record can round-trip; this does not
        // establish retention permission for real received messages.
        val bytes = DeletedArchiveCodec.encodeForEncryption(incoming,"42")
        assertEquals(incoming,DeletedArchiveCodec.decodeAfterDecryption(bytes,"42"))
        assertThrows(IllegalArgumentException::class.java) { DeletedArchiveCodec.encodeForEncryption(own,"42") }
        assertThrows(IllegalArgumentException::class.java) { DeletedArchiveCodec.encodeForEncryption(mixed,"42") }

        // Exercise raw v1 input since the corrected encoder refuses the row.
        val invalid = """{"format":"ProMaxDeletedPayload","version":1,"accountId":"42","messages":[{"accountId":"42","chatId":"-5","messageId":"11","senderId":"42","time":"1730000000000","text":"fixture","deleted":true}]}"""
        assertThrows(IllegalArgumentException::class.java) { DeletedArchiveCodec.decodeAfterDecryption(invalid.toByteArray(),"42") }
        assertThrows(IllegalArgumentException::class.java) { DeletedArchiveCodec.merged(incoming,mixed,"42") }
        assertThrows(IllegalArgumentException::class.java) { DeletedArchiveCodec.merged(own,incoming,"42") }
        assertEquals(listOf(row()),incoming.messages)
    }

    @Test fun deletedPayloadAccountAndMerge() {
        val existing = DeletedArchivePayload("42",listOf(row()))
        val incoming = DeletedArchivePayload("42",listOf(row(text="not replacing"),row("11"),row("11")))
        val bytes = DeletedArchiveCodec.encodeForEncryption(incoming,"42")
        val decoded = DeletedArchiveCodec.decodeAfterDecryption(bytes,"42")
        val (merged,added) = DeletedArchiveCodec.merged(existing,decoded,"42")
        assertEquals(1,added)
        assertEquals(listOf(row(),row("11")),merged.messages)
        assertEquals(0,DeletedArchiveCodec.merged(merged,decoded,"42").second)
        assertThrows(Exception::class.java) { DeletedArchiveCodec.decodeAfterDecryption(bytes,"43") }
        assertThrows(Exception::class.java) { DeletedArchiveCodec.decodeAfterDecryption(bytes,"042") }
        assertThrows(Exception::class.java) { DeletedArchiveCodec.merged(existing,decoded,"43") }
    }

    @Test fun deletedPayloadRejectCrossAccountInvalidAndConflictingDuplicates() {
        assertThrows(Exception::class.java) { DeletedArchiveCodec.encodeForEncryption(DeletedArchivePayload("42",listOf(row(account="43"))),"42") }
        assertThrows(Exception::class.java) { DeletedArchiveCodec.encodeForEncryption(DeletedArchivePayload("42",listOf(row(),row(text="different"))),"42") }
        assertThrows(Exception::class.java) { DeletedArchiveCodec.encodeForEncryption(DeletedArchivePayload("42",listOf(row(text="a".repeat(DeletedArchiveCodec.MAX_TEXT_BYTES+1)))),"42") }
        val bad = """{"format":"ProMaxDeletedPayload","version":1,"accountId":"42","messages":[{"accountId":"42","chatId":"-5","messageId":"10","senderId":"100","time":"1730000000000","text":"fixture","deleted":false}]}"""
        assertThrows(Exception::class.java) { DeletedArchiveCodec.decodeAfterDecryption(bad.toByteArray(),"42") }
        val badId = """{"format":"ProMaxDeletedPayload","version":1,"accountId":42,"messages":[]}"""
        assertThrows(Exception::class.java) { DeletedArchiveCodec.decodeAfterDecryption(badId.toByteArray(),"42") }
        val foreign = """{"format":"ProMaxDeletedPayload","version":1,"accountId":"42","messages":[{"accountId":"43","chatId":"-5","messageId":"10","senderId":"100","time":"1730000000000","text":"fixture","deleted":true}]}"""
        assertThrows(Exception::class.java) { DeletedArchiveCodec.decodeAfterDecryption(foreign.toByteArray(),"42") }
    }
}
