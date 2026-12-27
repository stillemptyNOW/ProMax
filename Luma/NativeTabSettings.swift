import SwiftUI

extension TabBarLayout {
    static let storageKey = "appearance.primaryTabs"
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
    @AppStorage(TabBarLayout.storageKey) private var encoded = TabBarLayout().encoded

    private func update(_ change: (inout TabBarLayout) -> Void) {
        guard !ScreenshotFixture.active else { return }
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
                    Toggle(tab.title,isOn:Binding(
                        get:{ layout.order.contains(tab) },
                        set:{ visible in update { $0.setVisible(tab,visible) } }
                    )).proMaxRow()
                }
            }
            Button("Вернуть стандартный вид") { update { $0 = TabBarLayout() } }
                .disabled(layout == TabBarLayout()).proMaxRow()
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
    }
}
