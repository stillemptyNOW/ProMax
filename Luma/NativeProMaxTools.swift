import Foundation

/// A compile-time port of the bundled ProMax Tools commands. No interpreter,
/// URL loading, permission bridge, account data, notification or send API.
enum NativeProMaxTools {
    static let enabledKey = "promax.native.toolbox.v1.enabled"
    static let maxUnits = 8_000
    enum Command: String, CaseIterable {
        case help = "/promax", fix = "/pmfix", clean = "/pmclean", checklist = "/pmchecklist", choose = "/pmchoose"
        var detail: String {
            switch self {
            case .help: "Список команд"
            case .fix: "Исправить русскую или английскую раскладку"
            case .clean: "Убрать лишние пробелы и невидимые символы"
            case .checklist: "Сделать чек-лист из пунктов через |"
            case .choose: "Выбрать один из вариантов через |"
            }
        }
    }
    enum Output: Equatable { case help, text(String), problem(String) }

    // Only inspect a short leading token during ordinary typing: a large draft
    // must not turn a recognized command into a normal outgoing message.
    static func command(in draft: String) -> Command? {
        guard draft.utf8.first == 47 else { return nil }
        var token = ""
        for scalar in draft.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { break }
            guard scalar.isASCII, token.utf8.count < 16 else { return nil }
            token.unicodeScalars.append(scalar)
        }
        return Command(rawValue:token.lowercased())
    }

    static func preview(_ draft: String, chooseIndex: (Int) -> Int = { Int.random(in: 0..<$0) }) -> Output {
        guard let command = command(in:draft) else { return .problem("Неизвестная команда.") }
        guard draft.utf16.prefix(maxUnits+1).count <= maxUnits else { return .problem("Сократите команду до 8000 символов.") }
        let text = draft.dropFirst(command.rawValue.count).trimmingCharacters(in:.whitespacesAndNewlines)
        if command == .help { return .help }
        guard !text.isEmpty else { return .problem("Введите текст после команды.") }
        let value: String
        switch command {
        case .help: return .help
        case .fix:
            let latin = Array("qwertyuiop[]asdfghjkl;'zxcvbnm,.".unicodeScalars)
            let cyrillic = Array("йцукенгшщзхъфывапролджэячсмитьбю".unicodeScalars)
            let counts = text.unicodeScalars.reduce(into:(0,0)) { counts, s in
                switch s.value {
                case 65...90, 97...122: counts.0 += 1
                case 0x410...0x44f, 0x401, 0x451: counts.1 += 1
                default: break
                }
            }
            let (src,dst) = counts.0 >= counts.1 ? (latin,cyrillic) : (cyrillic,latin)
            let pairs = Dictionary(uniqueKeysWithValues:zip(src,dst))
            value = text.unicodeScalars.map { s -> String in
                let original = String(s), lower = original.lowercased()
                guard lower.unicodeScalars.count == 1, let k = lower.unicodeScalars.first,
                      let mapped = pairs[k] else { return original }
                return original == lower ? String(mapped) : String(mapped).uppercased()
            }.joined()
        case .clean:
            // As in the original toolbox, this intentionally removes ZWJ and
            // direction controls. Always show the exact result before applying.
            var result = text.unicodeScalars.filter { s in
                switch s.value {
                case 0x200b...0x200f, 0x202a...0x202e, 0x2060...0x2069, 0xfeff: return false
                default: return true
                }
            }.map(String.init).joined()
            result = result.replacingOccurrences(of:#"[^\S\r\n]+"#,with:" ",options:.regularExpression)
            result = result.replacingOccurrences(of:#" *\r?\n *"#,with:"\n",options:.regularExpression)
            value = result.replacingOccurrences(of:"\n{3,}",with:"\n\n",options:.regularExpression)
        case .checklist, .choose:
            let parts = text.components(separatedBy:CharacterSet(charactersIn:"|").union(.newlines))
                .map { $0.trimmingCharacters(in:.whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if command == .checklist {
                guard (1...50).contains(parts.count) else { return .problem("Укажите от 1 до 50 пунктов через |.") }
                value = parts.map { "☐ " + $0 }.joined(separator:"\n")
            } else {
                guard (2...30).contains(parts.count) else { return .problem("Укажите от 2 до 30 вариантов через |.") }
                let index = chooseIndex(parts.count)
                guard parts.indices.contains(index) else { return .problem("Не удалось выбрать вариант.") }
                value = "Выбор: " + parts[index]
            }
        }
        guard !value.isEmpty, value.utf16.count <= maxUnits else { return .problem("Результат пуст или длиннее 8000 символов.") }
        return .text(value)
    }

    struct Review: Identifiable {
        let id = UUID()
        let room: NativeDraftSendLedger.Room
        let source: String
        let output: Output

        static func open(draft:String,room:NativeDraftSendLedger.Room?,ledger:NativeDraftSendLedger,
                         enabled:Bool,active:Bool) -> Self? {
            guard enabled, active, let room, ledger.status(in:room) == .editing,
                  command(in:draft) != nil, ledger.text(in:room) == draft else { return nil }
            return Self(room:room,source:draft,output:preview(draft))
        }

        func isCurrent(room visible:NativeDraftSendLedger.Room?,ledger:NativeDraftSendLedger,
                       enabled:Bool,active:Bool) -> Bool {
            enabled && active && visible == room && ledger.status(in:room) == .editing && ledger.text(in:room) == source
        }
    }
}
