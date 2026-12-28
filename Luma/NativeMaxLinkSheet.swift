import SwiftUI

private struct ReviewMaxLinkKey: EnvironmentKey {
    static let defaultValue: (@MainActor (NativeMaxLink) -> Void)? = nil
}

extension EnvironmentValues {
    var reviewMaxLink: (@MainActor (NativeMaxLink) -> Void)? {
        get { self[ReviewMaxLinkKey.self] }
        set { self[ReviewMaxLinkKey.self] = newValue }
    }
}

struct NativeMaxLinkSheet: View {
    let seed: NativeMaxLink?
    let resolve: (NativeMaxLink) -> NativeMaxLink.Target?
    let confirm: (NativeMaxLink.Target) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var oversized = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let seed {
                        Text(verbatim: seed.address)
                    } else {
                        TextField("https://max.ru/…", text: Binding(get: { input }, set: {
                            oversized = $0.utf8.count > 256
                            input = oversized ? "" : $0
                        }))
                        .keyboardType(.URL).textInputAutocapitalization(.never)
                        .autocorrectionDisabled().privacySensitive()
                        .accessibilityIdentifier("max-link-input")
                    }
                } footer: {
                    Text("Только публичные каналы из ваших загруженных чатов вне архива. Подписка не оформляется.")
                }
                if let link = seed ?? NativeMaxLink(input) {
                    if let target = resolve(link) {
                        Text(verbatim: target.title).privacySensitive()
                        Button("Открыть канал") { confirm(target) }
                            .accessibilityIdentifier("max-link-confirm")
                    } else {
                        Text("Канал недоступен в текущем списке чатов.")
                    }
                } else if oversized || !input.isEmpty {
                    Text("Нужна прямая ссылка вида https://max.ru/имя без дополнительных параметров.")
                }
            }
            .navigationTitle("Ссылка MAX").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
            }
        }
    }
}
