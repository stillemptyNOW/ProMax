import SwiftUI
import UIKit

// The prefix lives outside UITextField. Only the typed national digits enter
// the binding. Unfilled positions are decoration, never clipboard/OTP data.
struct LoginPhoneField: UIViewRepresentable {
    let country: LoginCountry
    @Binding var digits: String

    final class Field: UITextField {
        let hint = UILabel()
        override func layoutSubviews() {
            super.layoutSubviews()
            hint.frame = textRect(forBounds:bounds)
        }
        func render(_ country: LoginCountry, _ digits: String) {
            let display = country.display(digits)
            if text != display { text = display }
            let guide = NSMutableAttributedString(string:country.mask)
            guide.addAttribute(.foregroundColor,value:UIColor.clear,range:NSRange(location:0,length:display.utf16.count))
            hint.attributedText = guide
            accessibilityHint = "Формат " + country.prefix + " " + country.mask
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: LoginPhoneField
        init(_ parent: LoginPhoneField) { self.parent = parent }
        func textField(_ field:UITextField,shouldChangeCharactersIn range:NSRange,replacementString string:String) -> Bool {
            guard let field = field as? Field,
                  let edit = parent.country.edit(parent.digits,range:range,replacement:string) else { return false }
            parent.digits = edit.digits
            field.render(parent.country,edit.digits)
            if let caret = field.position(from:field.beginningOfDocument,offset:edit.caret) {
                field.selectedTextRange = field.textRange(from:caret,to:caret)
            }
            return false
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context:Context) -> Field {
        let field = Field()
        field.font = .monospacedSystemFont(ofSize:18,weight:.medium)
        field.hint.font = field.font
        field.hint.textColor = .placeholderText
        field.hint.isAccessibilityElement = false
        field.addSubview(field.hint)
        field.keyboardType = .numberPad
        field.textContentType = .telephoneNumber
        field.accessibilityIdentifier = "login-phone"
        field.accessibilityLabel = "Номер телефона"
        field.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        field.delegate = context.coordinator
        return field
    }
    func updateUIView(_ field:Field,context:Context) {
        context.coordinator.parent = self
        field.render(country,digits)
    }
}

struct LoginCountriesView: View {
    @Environment(\.dismiss) private var dismiss
    let list: [LoginCountry]
    let selected: LoginCountry
    let select: (LoginCountry) -> Void
    @State private var search = ""
    var body: some View {
        NavigationStack {
            List(list.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) ||
                $0.prefix.contains(search) || $0.id.localizedCaseInsensitiveContains(search) }) { item in
                Button {
                    select(item)
                    dismiss()
                } label: {
                    HStack {
                        Text(item.flag).font(.title2)
                        Text(item.name).foregroundStyle(.primary)
                        Spacer()
                        if item == selected { Image(systemName:"checkmark") }
                        Text(item.prefix).monospacedDigit().foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("login-country-" + item.id)
            }
            .navigationTitle("Страна номера")
            .searchable(text:$search,prompt:"Страна или код")
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("Отмена") { dismiss() } } }
        }
    }
}

struct LoginDeviceEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var draft: LoginDevice
    let save: (LoginDevice) -> Void
    @State private var search = ""
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        List(LoginDevice.presets.filter {
                            search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) ||
                            $0.os.localizedCaseInsensitiveContains(search)
                        }) { item in
                            DeviceRow(item:item,draft:$draft)
                        }
                        .navigationTitle("Модели").searchable(text:$search,prompt:"Модель или ОС")
                    } label: { Label("Выбрать модель",systemImage:"iphone") }
                    Button("Без подмены") { draft = .standard }
                }
                Section("Свой профиль") {
                    TextField("Название устройства",text:$draft.name)
                        .accessibilityLabel("Название устройства")
                    TextField("ОС, например iOS 17.5",text:$draft.os)
                        .accessibilityLabel("Операционная система")
                    TextField("Экран, например 1170x2532 3.0x",text:$draft.screen)
                        .accessibilityLabel("Параметры экрана")
                    if draft != .standard && !draft.valid {
                        Text("Введите название, ОС и экран в формате 1170x2532 3.0x.")
                            .foregroundStyle(.secondary).font(.footnote)
                    }
                }
                Section {
                    Text("Меняются только заявленные имя, ОС и экран. Сессия остаётся WEB. Часовой пояс — UTC. MAX видит IP и идентификатор установки. Настройка сохраняется на этом устройстве.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }.autocorrectionDisabled().textInputAutocapitalization(.never)
            .navigationTitle("Device Spoof").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("Сохранить") { save(draft); dismiss() }.disabled(draft != .standard && !draft.valid)
                }
            }
        }
    }
    private struct DeviceRow: View {
        @Environment(\.dismiss) private var dismiss
        let item: LoginDevice
        @Binding var draft: LoginDevice
        var body: some View {
            Button { draft = item; dismiss() } label: {
                VStack(alignment:.leading) {
                    Text(item.name)
                    Text(item.os + " · " + item.screen).font(.caption).foregroundStyle(.secondary)
                }
            }.buttonStyle(.plain)
        }
    }
}
