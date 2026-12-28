import SwiftUI
import UIKit

// Only current explicit UI preferences are transferable. The settings link
// is generated locally and never fetched. Applying needs preview + confirmation.
struct NativeSettingsTransferView: View {
    @AppStorage("showGreeting") private var greeting = false
    @AppStorage("confirmFirst") private var confirmFirst = true
    @AppStorage("confirmCalls") private var confirmCalls = true
    @AppStorage("appearance") private var appearance = 0
    @Environment(\.proMaxThemeSelection) private var themeSelection

    @State private var exported = ""
    @State private var input = ""
    @State private var preview: NativeSettingsPreview?
    @State private var previewBaseline: NativeSettingsPatch?
    @State private var confirm = false
    @State private var status: String?

    private var currentTheme: NativeAppearance {
        NativeAppearance(storageValue:appearance)
    }
    private var current: NativeSettingsPatch {
        NativeSettingsPatch(showGreeting:greeting, confirmFirst:confirmFirst,
                            confirmCalls:confirmCalls, appearance:currentTheme, themePreset:themeSelection?.wrappedValue)
    }

    var body: some View {
        Form {
            Section {
                Button("Создать ссылку", systemImage:"link") {
                    do {
                        exported = try NativeSettingsLink.encode(current)
                        status = nil
                    } catch { status = "Не удалось создать ссылку." }
                }
                if !exported.isEmpty {
                    Text(exported).font(.footnote).textSelection(.enabled)
                    Button("Скопировать ссылку",systemImage:"doc.on.doc") {
                        UIPasteboard.general.string = exported
                        status = "Ссылка скопирована."
                    }
                    ShareLink(item:exported) { Label("Поделиться ссылкой",systemImage:"square.and.arrow.up") }
                }
            } header: {
                Text("Экспорт")
            } footer: {
                Text("Ссылка создаётся на устройстве. Включает только приветствие, подтверждения отправки и звонков, а также оформление. Сообщения, аккаунты, пароли и ключи не экспортируются.")
            }
            Section {
                TextField("Вставьте ссылку ProMax",text:Binding(get:{input},set:{ value in
                    invalidatePreview()
                    if value.utf8.count <= NativeSettingsLink.maxLength { input = value; status = nil }
                    else { status = "Ссылка слишком длинная." }
                }),axis:.vertical)
                    .lineLimit(2...5)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Вставить из буфера",systemImage:"doc.on.clipboard") {
                    if let text = UIPasteboard.general.string, text.utf8.count <= NativeSettingsLink.maxLength {
                        input = text; invalidatePreview(); status = nil
                    } else { invalidatePreview(); status = "В буфере нет допустимой ссылки." }
                }
                Button("Проверить ссылку",systemImage:"checkmark.shield") {
                    do {
                        preview = try NativeSettingsLink.preview(input,supportedAppearances:Set(NativeAppearance.allCases))
                        previewBaseline = current
                        status = nil
                    } catch {
                        invalidatePreview()
                        status = "Ссылка недействительна или содержит неподдерживаемые настройки. Короткие серверные и полные старые ссылки Flutter не загружаются."
                    }
                }.disabled(input.isEmpty || input.utf8.count > NativeSettingsLink.maxLength)
            } header: {
                Text("Импорт")
            } footer: {
                Text("Настройки не меняются, пока вы не проверите и не подтвердите импорт.")
            }
            if let preview, previewBaseline == current {
                Section("Что изменится") {
                    if let value = preview.patch.showGreeting { change("Приветствие",before:state(greeting),after:state(value)) }
                    if let value = preview.patch.confirmFirst { change("Подтверждать первое сообщение",before:state(confirmFirst),after:state(value)) }
                    if let value = preview.patch.confirmCalls { change("Подтверждать звонки",before:state(confirmCalls),after:state(value)) }
                    if let value = preview.patch.appearance { change("Оформление",before:theme(currentTheme),after:theme(value)) }
                    if let value = preview.patch.themePreset { change("Палитра ProMax",before:(themeSelection?.wrappedValue ?? .system).title,after:value.title) }
                    if !preview.skipped.isEmpty { Text("Не будут применены: " + preview.skipped.joined(separator:", ")).foregroundStyle(.secondary) }
                    Button("Применить настройки") { if previewBaseline == current { confirm = true } }
                }
            }
            if let status { Section { Text(status).foregroundStyle(.secondary) } }
        }
        .proMaxList().proMaxBars().navigationTitle("Настройки по ссылке")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of:current) { _,_ in
            exported = ""
            if preview != nil || confirm {
                invalidatePreview()
                status = "Настройки изменились. Проверьте ссылку повторно."
            }
        }
        .confirmationDialog("Применить показанные настройки?",isPresented:$confirm,titleVisibility:.visible) {
            Button("Применить") { apply() }
            Button("Отмена",role:.cancel) {}
        } message: { Text("Изменятся только показанные параметры. Остальные данные останутся без изменений.") }
    }

    private func change(_ title:String,before:String,after:String) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(title)
            Text(before + " → " + after).font(.caption).foregroundStyle(.secondary)
        }.accessibilityElement(children:.combine)
    }
    private func state(_ value:Bool) -> String { value ? "Включено" : "Выключено" }
    private func theme(_ value:NativeAppearance) -> String { value.title }

    private func invalidatePreview() {
        preview = nil
        previewBaseline = nil
        confirm = false
    }
    private func apply() {
        guard let patch = preview?.patch, previewBaseline == current,
              patch.themePreset == nil || themeSelection != nil else {
            invalidatePreview()
            status = "Настройки изменились. Проверьте ссылку повторно."
            return
        }
        // Clear the reviewed candidate before our own AppStorage changes, so
        // onChange cannot confuse a successful apply with a stale preview.
        invalidatePreview()
        if let value = patch.showGreeting { greeting = value }
        if let value = patch.confirmFirst { confirmFirst = value }
        if let value = patch.confirmCalls { confirmCalls = value }
        if let value = patch.appearance {
            appearance = value.storageValue
        }
        if let value = patch.themePreset, let themeSelection { themeSelection.wrappedValue = value }
        input = ""
        status = "Настройки применены."
    }
}
