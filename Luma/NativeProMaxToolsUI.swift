import SwiftUI

struct NativeProMaxToolsSettings: View {
    @AppStorage(NativeProMaxTools.enabledKey) private var enabled = false
    @State private var review = false
    var body: some View {
        Form {
            Section {
                LabeledContent("ProMax Tools",value:enabled ? "Включён" : "Выключен")
                Button(enabled ? "Выключить на этом iPhone" : "Посмотреть и включить") {
                    if enabled { enabled = false } else { review = true }
                }.accessibilityIdentifier("toolbox-enable")
            } header: { Text("Встроенный набор") } footer: {
                Text("Команды входят в приложение. Формат .pmx, установка по ссылке и сторонний JavaScript на iOS не поддерживаются.")
            }
            Section("Команды") {
                ForEach(NativeProMaxTools.Command.allCases,id:\.rawValue) { cmd in
                    VStack(alignment:.leading,spacing:4) {
                        Text(verbatim:cmd.rawValue).font(.body.monospaced())
                        Text(cmd.detail).font(.caption).foregroundStyle(.secondary)
                    }.proMaxRow()
                }
            }
            Section {
                Text("В чате наберите, например, /pmfix ghbdtn. Нажмите волшебную палочку, проверьте результат и вставьте его в черновик. Для отправки нужно отдельно нажать стрелку.")
            }
        }.proMaxList().navigationTitle("Плагины")
        .confirmationDialog("Включить ProMax Tools?",isPresented:$review,titleVisibility:.visible) {
            Button("Включить на этом iPhone") { enabled = true }
            Button("Отмена", role:.cancel) {}
        } message: {
            Text("Набор обрабатывает только введённые вами команды и аргументы на устройстве. У него нет доступа к переписке, ответам, контактам, сети или отправке.")
        }
    }
}

struct NativeProMaxToolsPreview: View {
    let output: NativeProMaxTools.Output
    let apply: () -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                switch output {
                case .help:
                    ForEach(NativeProMaxTools.Command.allCases,id:\.rawValue) { cmd in
                        VStack(alignment:.leading) { Text(verbatim:cmd.rawValue); Text(cmd.detail).font(.caption) }
                    }
                case .problem(let info): Text(info)
                case .text(let result):
                    Section("Результат на устройстве") { Text(verbatim:result) }
                    Button("Заменить команду в черновике",action:apply)
                        .accessibilityIdentifier("toolbox-apply")
                }
            }.proMaxList()
            .navigationTitle("ProMax Tools").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("Закрыть") { dismiss() } } }
        }
    }
}
