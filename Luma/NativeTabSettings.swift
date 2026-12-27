import SwiftUI

extension TabBarLayout {
    static let storageKey = "appearance.primaryTabs"
}

// Only the actual tab host supplies an editor binding. The production
// binding is persisted by its @AppStorage wrapper, the optional fixture
// binding is purely local @State, and ordinary captures have no editor.
private struct NativeTabEditorLayoutKey:EnvironmentKey {
    static let defaultValue:Binding<String>? = nil
}
extension EnvironmentValues {
    var nativeTabEditorLayout:Binding<String>? {
        get { self[NativeTabEditorLayoutKey.self] }
        set { self[NativeTabEditorLayoutKey.self] = newValue }
    }
}

enum NativeTabEditorFixture {
    static var active:Bool {
        #if DEBUG && targetEnvironment(simulator)
        let args=ProcessInfo.processInfo.arguments
        guard ScreenshotFixture.active, let preview=args.firstIndex(of:"--promax-preview"),
              args.indices.contains(preview+1),args[preview+1]=="chats" else { return false }
        return args.contains("--promax-test-primary-tabs")
        #else
        return false
        #endif
    }
}

extension PrimaryTab {
    var title: String {
        switch self {
        case .chats: "Чаты"
        case .contacts: "Контакты"
        case .calls: "Звонки"
        case .settings: "Настройки"
        }
    }

    var symbol: String {
        switch self {
        case .chats: "bubble.left.and.bubble.right.fill"
        case .contacts: "person.crop.circle.fill"
        case .calls: "phone.fill"
        case .settings: "gearshape.fill"
        }
    }
}

struct NativeTabSettings: View {
    @Binding var encoded: String

    private func update(_ change: (inout TabBarLayout) -> Void) {
        var latest = TabBarLayout(restoring:encoded)
        change(&latest)
        encoded = latest.encoded
    }

    var body: some View {
        let layout = TabBarLayout(restoring:encoded)
        Form {
            Section {
                ForEach(layout.order) { tab in
                    HStack {
                        Label(tab.title,systemImage:tab.symbol)
                        Spacer()
                        moveButton(tab,up:true,disabled:tab == layout.order.first)
                        moveButton(tab,up:false,disabled:tab == layout.order.last)
                    }.proMaxRow()
                }
            } header: { Text("Порядок вкладок") } footer: {
                Text("Вверху списка — крайняя левая вкладка. При запуске открываются чаты.")
            }
            Section("Показывать на панели") {
                ForEach(PrimaryTab.allCases.filter { !$0.essential }) { tab in
                    HStack {
                        Text(tab.title).accessibilityHidden(true)
                        Spacer()
                        Toggle(tab.title,isOn:Binding(
                            get:{ TabBarLayout(restoring:encoded).order.contains(tab) },
                            set:{ visible in update { $0.setVisible(tab,visible) } }
                        ))
                        .labelsHidden()
                        .fixedSize()
                        .accessibilityLabel(Text(tab.title))
                        .accessibilityIdentifier("native-tab-visible-\(tab.rawValue)")
                    }.proMaxRow()
                }
            }
            Button("Вернуть стандартный вид") { update { $0 = TabBarLayout() } }
                .disabled(layout == TabBarLayout()).proMaxRow()
                .accessibilityIdentifier("native-tab-reset")
        }
        .proMaxList().proMaxBars().navigationTitle("Панель вкладок")
        .toolbar(.hidden,for:.tabBar)
    }

    private func moveButton(_ tab: PrimaryTab, up: Bool, disabled: Bool) -> some View {
        Button {
            update { layout in
                guard let current = layout.order.firstIndex(of:tab) else { return }
                layout.move(tab,to:current + (up ? -1 : 1))
            }
        } label: {
            Image(systemName:up ? "arrow.up" : "arrow.down")
                .frame(width:44,height:44).contentShape(Rectangle())
        }
        .buttonStyle(.borderless).disabled(disabled)
        .accessibilityLabel(Text(up ? "Переместить «\(tab.title)» выше" : "Переместить «\(tab.title)» ниже"))
        .accessibilityIdentifier("native-tab-move-\(tab.rawValue)-\(up ? "up":"down")")
    }
}
