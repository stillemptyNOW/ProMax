import SwiftUI
import UIKit

extension NativeAppearance {
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark, .oled: return .dark
        }
    }

    var title: String {
        switch self {
        case .system: return "Системное"
        case .light: return "Светлое"
        case .dark: return "Тёмное"
        case .oled: return "OLED Black (#000000)"
        }
    }
}

private struct ProMaxAppearanceKey: EnvironmentKey {
    static let defaultValue = NativeAppearance.system
}

extension EnvironmentValues {
    var proMaxAppearance: NativeAppearance {
        get { self[ProMaxAppearanceKey.self] }
        set { self[ProMaxAppearanceKey.self] = newValue }
    }
}

private struct ProMaxThemePresetKey: EnvironmentKey {
    static let defaultValue = NativeThemePreset.system
}
private struct ProMaxThemeSelectionKey: EnvironmentKey {
    static let defaultValue: Binding<NativeThemePreset>? = nil
}

extension EnvironmentValues {
    var proMaxThemePreset: NativeThemePreset {
        get { self[ProMaxThemePresetKey.self] }
        set { self[ProMaxThemePresetKey.self] = newValue }
    }
    var proMaxThemeSelection: Binding<NativeThemePreset>? {
        get { self[ProMaxThemeSelectionKey.self] }
        set { self[ProMaxThemeSelectionKey.self] = newValue }
    }
}

private extension NativeThemeRGB {
    var uiColor: UIColor { UIColor(red:CGFloat(red),green:CGFloat(green),blue:CGFloat(blue),alpha:1) }
}

extension NativeThemePreset {
    var previewColors: [Color] { previewHex.map { Color(uiColor:NativeThemeRGB(hex:$0).uiColor) } }

    func accent(fallback: Color) -> Color {
        guard self != .system else { return fallback }
        return Color(uiColor:UIColor { traits in
            self.foreground(dark:traits.userInterfaceStyle == .dark,
                highContrast:traits.accessibilityContrast == .high)?.uiColor ?? .label
        })
    }
    func controlFill(fallback: Color) -> Color {
        guard self != .system else { return fallback }
        return Color(uiColor:UIColor { traits in
            self.whiteTextFill(highContrast:traits.accessibilityContrast == .high)?.uiColor ?? .black
        })
    }
}

// OLED keeps major app-owned surfaces true black. Distinct content remains
// legible with low neutral elevation and a high-contrast control outline.
enum ProMaxOLEDPalette {
    static let canvas = Color.black
    static let elevated = Color(red:16.0/255.0,green:16.0/255.0,blue:16.0/255.0)
    static let incoming = Color(red:28.0/255.0,green:28.0/255.0,blue:28.0/255.0)
    static let controlOutline = Color(red:112.0/255.0,green:112.0/255.0,blue:120.0/255.0)
}

private struct ProMaxCanvasModifier: ViewModifier {
    @Environment(\.proMaxAppearance) private var appearance
    @ViewBuilder func body(content: Content) -> some View {
        content.background((appearance == .oled ? ProMaxOLEDPalette.canvas : Color.clear).ignoresSafeArea())
    }
}

private struct ProMaxListModifier: ViewModifier {
    @Environment(\.proMaxAppearance) private var appearance
    @ViewBuilder func body(content: Content) -> some View {
        content.scrollContentBackground(appearance == .oled ? .hidden : .automatic)
            .background(appearance == .oled ? ProMaxOLEDPalette.canvas : Color.clear)
    }
}

private struct ProMaxRowModifier: ViewModifier {
    @Environment(\.proMaxAppearance) private var appearance
    @ViewBuilder func body(content: Content) -> some View {
        if appearance == .oled { content.listRowBackground(ProMaxOLEDPalette.canvas) }
        else { content }
    }
}

private struct ProMaxBarsModifier: ViewModifier {
    @Environment(\.proMaxAppearance) private var appearance
    let tabBar: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if appearance == .oled {
            if tabBar {
                content.toolbarBackground(ProMaxOLEDPalette.canvas,for:.navigationBar,.tabBar)
                    .toolbarBackground(.visible,for:.navigationBar,.tabBar)
            } else {
                content.toolbarBackground(ProMaxOLEDPalette.canvas,for:.navigationBar)
                    .toolbarBackground(.visible,for:.navigationBar)
            }
        } else { content }
    }
}

private struct ProMaxPresentationModifier: ViewModifier {
    @Environment(\.proMaxAppearance) private var appearance
    @ViewBuilder func body(content: Content) -> some View {
        if appearance == .oled { content.presentationBackground(ProMaxOLEDPalette.canvas) }
        else { content }
    }
}

private struct ProMaxChatGlassModifier: ViewModifier {
    @Environment(\.proMaxAppearance) private var appearance
    @ViewBuilder func body(content: Content) -> some View {
        if appearance == .oled {
            content.background(ProMaxOLEDPalette.canvas,in:Capsule())
                .overlay { Capsule().strokeBorder(ProMaxOLEDPalette.controlOutline,lineWidth:1).allowsHitTesting(false) }
        } else if #available(iOS 26, *) {
            content.glassEffect(.regular,in:.capsule)
        } else {
            content.background(.thinMaterial,in:Capsule())
        }
    }
}

private struct ProMaxCardModifier: ViewModifier {
    @Environment(\.proMaxAppearance) private var appearance
    let radius: CGFloat
    @ViewBuilder func body(content: Content) -> some View {
        if appearance == .oled {
            content.background(ProMaxOLEDPalette.elevated,in:RoundedRectangle(cornerRadius:radius))
        } else {
            content.background(.thinMaterial,in:RoundedRectangle(cornerRadius:radius))
        }
    }
}

extension View {
    func proMaxCanvas() -> some View { modifier(ProMaxCanvasModifier()) }
    func proMaxList() -> some View { modifier(ProMaxListModifier()) }
    func proMaxRow() -> some View { modifier(ProMaxRowModifier()) }
    func proMaxBars(tabBar:Bool = false) -> some View { modifier(ProMaxBarsModifier(tabBar:tabBar)) }
    func proMaxPresentation() -> some View { modifier(ProMaxPresentationModifier()) }
    func chatGlass() -> some View { modifier(ProMaxChatGlassModifier()) }
    func proMaxCard(radius:CGFloat) -> some View { modifier(ProMaxCardModifier(radius:radius)) }
}
