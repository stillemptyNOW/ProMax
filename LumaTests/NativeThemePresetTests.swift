import XCTest
@testable import ProMax

final class NativeThemePresetTests: XCTestCase {
    private func link(_ json:String, prefix:String) -> String {
        "https://proma-x.xyz/settings#" + prefix + Data(json.utf8).base64EncodedString()
            .replacingOccurrences(of:"=",with:"").replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_")
    }

    func testExactLegacyPaletteCatalogAndFailSafeRestore() {
        let expected:[NativeThemePreset:UInt32] = [.graphite:0xE4E4EA,.aurora:0x7B5CFF,.sunset:0xFF6B4A,
            .ocean:0x1FA2FF,.forest:0x2E9E6B,.neon:0x00E5FF,.sakura:0xFF8FB8,.winter:0x8EC5FF,.night:0x5B6CFF]
        XCTAssertEqual(NativeThemePreset.allCases.count,10)
        XCTAssertEqual(Set(NativeThemePreset.allCases.map(\.rawValue)),
            ["system","graphite","aurora","sunset","ocean","forest","neon","sakura","winter","night"])
        XCTAssertNil(NativeThemePreset.system.accentHex)
        for (preset,rgb) in expected {
            XCTAssertEqual(preset.accentHex,rgb)
            XCTAssertEqual(NativeThemePreset.restore(preset.rawValue),preset)
            XCTAssertEqual(preset.previewHex.count,2)
        }
        XCTAssertEqual(NativeThemePreset.restore(nil),.system)
        for invalid in ["", "Aurora", "neon\n", "0xFFFFFF", "<script>", String(repeating:"a",count:1000)] {
            XCTAssertEqual(NativeThemePreset.restore(invalid),.system)
        }
        XCTAssertEqual(NativeThemePreset.night.previewHex,[0x1B1F4B,0x000000])
    }

    func testAllThemeColorRolesRemainLegible() throws {
        let white = NativeThemeRGB(hex:0xFFFFFF), black = NativeThemeRGB(hex:0x000000)
        let darkPanel = NativeThemeRGB(hex:0x1C1C1E), lightPanel = NativeThemeRGB(hex:0xF2F2F7)
        XCTAssertEqual(white.contrast(with:black),21,accuracy:0.00001)
        for preset in NativeThemePreset.allCases where preset != .system {
            for high in [false,true] {
                let minimum = high ? 7.0 : 4.5
                let dark = try XCTUnwrap(preset.foreground(dark:true,highContrast:high))
                let light = try XCTUnwrap(preset.foreground(dark:false,highContrast:high))
                let fill = try XCTUnwrap(preset.whiteTextFill(highContrast:high))
                XCTAssertGreaterThanOrEqual(dark.contrast(with:darkPanel),minimum,"\(preset) dark")
                XCTAssertGreaterThanOrEqual(dark.contrast(with:black),minimum,"\(preset) OLED")
                XCTAssertGreaterThanOrEqual(light.contrast(with:lightPanel),minimum,"\(preset) light")
                XCTAssertGreaterThanOrEqual(fill.contrast(with:white),minimum,"\(preset) white labels")
            }
        }
        XCTAssertNil(NativeThemePreset.system.foreground(dark:true))
        XCTAssertNil(NativeThemePreset.system.whiteTextFill())
    }

    func testV3RoundTripAndOlderVersionCompatibility() throws {
        for preset in NativeThemePreset.allCases {
            for appearance in NativeAppearance.allCases {
                let patch = NativeSettingsPatch(showGreeting:true,appearance:appearance,themePreset:preset)
                let encoded = try NativeSettingsLink.encode(patch)
                XCTAssertTrue(encoded.contains("#native3."))
                XCTAssertEqual(try NativeSettingsLink.preview(encoded,supportsAppearance:true).patch,patch)
                let onlyBasic = try NativeSettingsLink.preview(encoded,supportsAppearance:false)
                XCTAssertEqual(onlyBasic.patch,NativeSettingsPatch(showGreeting:true))
                XCTAssertEqual(onlyBasic.skipped,["appearance","themePreset"])
                let noPreset = try NativeSettingsLink.preview(encoded,supportedAppearances:[appearance],supportedThemePresets:[])
                XCTAssertEqual(noPreset.patch,NativeSettingsPatch(showGreeting:true,appearance:appearance))
                XCTAssertEqual(noPreset.skipped,["themePreset"])
            }
        }
        let presetOnly = try NativeSettingsLink.encode(.init(themePreset:.system))
        XCTAssertEqual(try NativeSettingsLink.preview(presetOnly,supportsAppearance:true).patch.themePreset,.system)
        XCTAssertThrowsError(try NativeSettingsLink.preview(presetOnly,supportsAppearance:false))
        XCTAssertTrue(try NativeSettingsLink.encode(.init(appearance:.dark)).contains("#native1."))
        XCTAssertTrue(try NativeSettingsLink.encode(.init(appearance:.oled)).contains("#native2."))
    }

    func testLegacyPresetSubsetAndInvalidEnvelopes() throws {
        func old(_ settings:String) -> String {
            link(#"{"format":"ProMax","version":1,"settings":{\#(settings)}}"#,prefix:"v1.")
        }
        for preset in NativeThemePreset.allCases {
            let portable = try NativeSettingsLink.preview(old(#""promax_theme_preset":"\#(preset.rawValue)""#),supportsAppearance:true)
            XCTAssertEqual(portable.patch.themePreset,preset)
            XCTAssertNil(portable.patch.appearance)
        }
        let combined = try NativeSettingsLink.preview(old(#""app_theme_mode":"dark","app_amoled":true,"promax_theme_preset":"night""#),supportsAppearance:true)
        XCTAssertEqual(combined.patch,.init(appearance:.oled,themePreset:.night))
        for invalid in [#""promax_theme_preset":"<script>""#, #""promax_theme_preset":true"#,
                        #""promax_theme_preset":"night","app_accent_seed":4294967295"#,
                        #""app_amoled":true,"promax_theme_preset":"night""#,
                        #""app_theme_mode":"system","app_amoled":true,"promax_theme_preset":"night""#,
                        #""promax_theme_preset":"neon","promax_theme_preset":"winter""#] {
            XCTAssertThrowsError(try NativeSettingsLink.preview(old(invalid),supportsAppearance:true))
        }
        func native(_ version:String,_ settings:String,prefix:String = "native3.") -> String {
            link(#"{"format":"ProMaxNativeSettings","version":\#(version),"settings":{\#(settings)}}"#,prefix:prefix)
        }
        for invalid in [native("3",#""appearance":"oled""#), native("3",#""themePreset":"night","themePreset":"neon""#),
                        native("3",#""themePreset":"night","javascript":"alert(1)""#), native("3",#""themePreset":false"#),
                        native("3",#""themePreset":"neon ""#), native("3.0",#""themePreset":"neon""#),
                        native("3e0",#""themePreset":"neon""#), native("1",#""themePreset":"neon""#,prefix:"native1."),
                        native("2",#""themePreset":"neon","appearance":"oled""#,prefix:"native2.")] {
            XCTAssertThrowsError(try NativeSettingsLink.preview(invalid,supportsAppearance:true))
        }
    }
}
