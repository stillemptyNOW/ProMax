import Foundation

struct LoginCountry: Identifiable, Equatable {
    let id: String
    let prefix: String
    let mask: String
    var length: Int { mask.filter { $0 == "0" }.count }
    var name: String { Locale(identifier:"ru").localizedString(forRegionCode:id) ?? id }
    var flag: String { id.unicodeScalars.compactMap { UnicodeScalar($0.value + 127397) }.map(String.init).joined() }

    // Formatting metadata only, from v1.3.0+124 lib/core/config/countries.dart.
    // The server's handshake, not this table or geolocation, determines membership.
    static let catalog: [String: Self] = {
        let data = """
AF|+93|00 000 0000
AL|+355|000 000 000
DZ|+213|000 00 00 00
AD|+376|000000
AO|+244|000 000 000
AG|+1268|000 0000
AR|+54|00 0000 0000
AM|+374|00 000 000
AU|+61|000 000 000
AT|+43|000 000 0000
AZ|+994|00 000 00 00
BS|+1242|000 0000
BH|+973|0000 0000
BD|+880|0000-000000
BB|+1246|000 0000
BY|+375|00 000-00-00
BE|+32|000 00 00 00
BZ|+501|000-0000
BJ|+229|00 00 00 00
BT|+975|00 000 000
BO|+591|00000000
BA|+387|00 000-000
BW|+267|00 000 000
BR|+55|00 00000 0000
BN|+673|000 0000
BG|+359|00 000 0000
BF|+226|00 00 00 00
BI|+257|00 00 00 00
CV|+238|000 00 00
KH|+855|000 000 000
CM|+237|000 000 000
CA|+1|000 000 0000
CF|+236|00 00 00 00
TD|+235|00 00 00 00
CL|+56|0 0000 0000
CN|+86|000 0000 0000
CO|+57|000 000 0000
KM|+269|000 0000
CG|+242|00 000 0000
CD|+243|000 000 000
CR|+506|0000 0000
CI|+225|00 00 00 00 00
HR|+385|00 000 0000
CU|+53|00000000
CY|+357|00 000 000
CZ|+420|000 000 000
DK|+45|00 00 00 00
DJ|+253|00 00 00 00
DM|+1767|000 0000
DO|+1809|000 0000
EC|+593|00 000 0000
EG|+20|00 0000 0000
SV|+503|0000 0000
GQ|+240|000 00 00 00
ER|+291|000 0000
EE|+372|0000 0000
SZ|+268|00 00 00 00
ET|+251|00 000 0000
FJ|+679|000 0000
FI|+358|00 000 00 00
FR|+33|0 00 00 00 00
GA|+241|00 00 00 00
GM|+220|000 0000
GE|+995|000 00 00 00
DE|+49|000 000 0000
GH|+233|00 000 0000
GR|+30|000 000 0000
GD|+1473|000 0000
GT|+502|0000 0000
GN|+224|000 00 00 00
GW|+245|000 000000
GY|+592|000-0000
HT|+509|00 00 0000
HN|+504|0000-0000
HU|+36|00 000 0000
IS|+354|000 0000
IN|+91|00000 00000
ID|+62|000 0000 0000
IR|+98|000 000 0000
IQ|+964|000 000 0000
IE|+353|00 000 0000
IL|+972|00-000-0000
IT|+39|000 000 0000
JM|+1876|000 0000
JP|+81|00-0000-0000
JO|+962|0 0000 0000
KZ|+7|000 000-00-00
KE|+254|000 000000
KI|+686|00 000000
KP|+850|00 000 000
KR|+82|00-0000-0000
KW|+965|0000 0000
KG|+996|000 00 00 00
LA|+856|000 000 000
LV|+371|00 000 000
LB|+961|00 000 000
LS|+266|00 000 000
LR|+231|00 000 000
LY|+218|00 000 0000
LI|+423|000 0000
LT|+370|000 00000
LU|+352|000 000 000
MG|+261|00 00 000 00
MW|+265|000 00 00 00
MY|+60|00-0000 0000
MV|+960|000 0000
ML|+223|00 00 00 00
MT|+356|0000 0000
MH|+692|000 0000
MR|+222|00 00 00 00
MU|+230|0000 0000
MX|+52|00 0000 0000
FM|+691|000 0000
MD|+373|00 000 000
MC|+377|00 00 00 00
MN|+976|0000 0000
ME|+382|00 000 000
MA|+212|000-000-000
MZ|+258|00 000 0000
MM|+95|000 000 000
NA|+264|00 000 0000
NR|+674|000 0000
NP|+977|000 000 0000
NL|+31|0 00 00 00 00
NZ|+64|00-000 0000
NI|+505|0000 0000
NE|+227|00 00 00 00
NG|+234|000 000 0000
MK|+389|00 000 000
NO|+47|000 00 000
OM|+968|0000 0000
PK|+92|000 0000000
PW|+680|000 0000
PA|+507|0000 0000
PG|+675|000 00 000
PY|+595|000 000 000
PE|+51|000 000 000
PH|+63|000 000 0000
PL|+48|000 000 000
PT|+351|000 000 000
QA|+974|0000 0000
RO|+40|000 000 0000
RU|+7|000 000-00-00
RW|+250|000 000 000
KN|+1869|000 0000
LC|+1758|000 0000
VC|+1784|000 0000
WS|+685|00 00000
SM|+378|00 00 00 00 00
ST|+239|000 0000
SA|+966|00 000 0000
SN|+221|00 000 00 00
RS|+381|00 000 0000
SC|+248|0 000 000
SL|+232|00 000000
SG|+65|0000 0000
SK|+421|000 000 000
SI|+386|00 000 000
SB|+677|000 0000
SO|+252|00 000 000
ZA|+27|00 000 0000
SS|+211|000 000 000
ES|+34|000 000 000
LK|+94|00 000 0000
SD|+249|00 000 0000
SR|+597|000-0000
SE|+46|00-000 00 00
CH|+41|00 000 00 00
SY|+963|000 000 000
TJ|+992|00 000 0000
TZ|+255|000 000 000
TH|+66|00-000 0000
TL|+670|0000 0000
TG|+228|00 00 00 00
TO|+676|000 0000
TT|+1868|000 0000
TN|+216|00 000 000
TR|+90|000 000 0000
TM|+993|00 00 00 00
TV|+688|000000
UG|+256|000 000 000
UA|+380|00 000 00 00
AE|+971|00 000 0000
GB|+44|0000 000000
US|+1|000 000 0000
UY|+598|0000 0000
UZ|+998|00 000 00 00
VU|+678|000 0000
VE|+58|000 000 0000
VN|+84|00 0000 0000
YE|+967|000 000 000
ZM|+260|00 000 0000
ZW|+263|00 000 0000
"""
        var result = [String:Self]()
        for row in data.split(separator:"\n") {
            let item = row.split(separator:"|")
            guard item.count == 3 else { continue }
            let key = String(item[0])
            result[key] = Self(id:key,prefix:String(item[1]),mask:String(item[2]))
        }
        return result
    }()

    static func allowed(_ raw: Any?) -> [Self] {
        guard let codes = raw as? [String], codes.count <= 512 else { return [] }
        var seen = Set<String>()
        return codes.compactMap {
            guard $0.utf8.count == 2, $0.allSatisfy({ $0.isASCII && $0.isLetter }),
                  seen.insert($0.uppercased()).inserted else { return nil }
            return catalog[$0.uppercased()]
        }
    }

    func display(_ digits: String) -> String {
        var rest = digits[...], result = ""
        for c in mask {
            if rest.isEmpty { break }
            result.append(c == "0" ? rest.removeFirst() : c)
        }
        return result
    }

    func number(_ digits: String) -> String? {
        guard digits.count == length, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return prefix + digits
    }

    func edit(_ digits: String, range: NSRange, replacement: String) -> (digits:String, caret:Int)? {
        let text = display(digits)
        guard replacement.utf8.count <= 80, let span = Range(range,in:text),
              replacement.allSatisfy({ ($0.isASCII && $0.isNumber) || "+ ()-\u{a0}\u{202f}‑".contains($0) })
        else { return nil }
        var start = text[..<span.lowerBound].filter(\.isNumber).count
        let end = text[..<span.upperBound].filter(\.isNumber).count
        if start == end && replacement.isEmpty && start > 0 { start -= 1 }
        var inserted = replacement.filter(\.isNumber)
        let full = start == 0 && end == digits.count
        if replacement.contains("+") {
            guard full, replacement.first == "+", replacement.filter({ $0 == "+" }).count == 1,
                  inserted.hasPrefix(prefix.dropFirst()), inserted.count == length + prefix.count - 1 else { return nil }
            inserted.removeFirst(prefix.count - 1)
        } else if full && inserted.count > length {
            if prefix == "+7" && inserted.count == 11 && inserted.first == "8" { inserted.removeFirst() }
            else if inserted.hasPrefix(prefix.dropFirst()) && inserted.count == length + prefix.count - 1 {
                inserted.removeFirst(prefix.count - 1)
            } else { return nil }
        }
        let result = String(digits.prefix(start)) + inserted + String(digits.dropFirst(end))
        guard result.count <= length else { return nil }
        return (result,display(String(result.prefix(start + inserted.count))).count)
    }
}

struct LoginDevice: Codable, Equatable, Identifiable {
    var name: String
    var os: String
    var screen: String
    var id: String { name }
    static let key = "session.profile"
    static let standard = Self(name:"Без подмены",os:"",screen:"")
    static let duo = Self(name:"iPhone Duo",os:"iOS",screen:"626x890 3.0x")
    // v1.3.0+124 lib/core/config/device_presets.dart. No copied identifiers.
    static let presets: [Self] = [
        Self(name:"iPhone 15 Pro Max",os:"iOS 17.5.1",screen:"1290x2796 3.0x"),
        Self(name:"iPhone 13",os:"iOS 16.7",screen:"1170x2532 3.0x"),
        Self(name:"iPad Pro 11-inch",os:"iPadOS 17.5",screen:"1668x2388 2.0x"),
        Self(name:"iPhone 14 Pro",os:"iOS 17.4.1",screen:"1179x2556 3.0x"),
        Self(name:"iPhone SE (2020)",os:"iOS 15.8",screen:"750x1334 2.0x"),
        Self(name:"iPhone 15",os:"iOS 17.1",screen:"1179x2556 3.0x"),
        Self(name:"iPad Air 5th Gen",os:"iPadOS 16.5",screen:"1640x2360 2.0x"),
        Self(name:"iPhone 15 Pro",os:"iOS 17.5",screen:"1179x2556 3.0x"),
        Self(name:"iPhone 14",os:"iOS 17.4",screen:"1170x2532 3.0x"),
        Self(name:"iPhone 12 Pro Max",os:"iOS 16.6",screen:"1284x2778 3.0x"),
        Self(name:"iPhone 11 Pro",os:"iOS 15.7",screen:"1125x2436 3.0x"),
        Self(name:"iPad Mini 6th Gen",os:"iPadOS 17.5",screen:"1488x2266 2.0x"),
        Self(name:"iPad 10th Gen",os:"iPadOS 16.7",screen:"1620x2160 2.0x"),
        Self(name:"iPhone 13 Pro",os:"iOS 17.3",screen:"1170x2532 3.0x"),
        Self(name:"iPhone 12",os:"iOS 16.5",screen:"1125x2436 3.0x"),
        Self(name:"iPad Pro 12.9-inch",os:"iPadOS 15.8",screen:"2048x2732 2.0x"),
        Self(name:"iPhone XS Max",os:"iOS 14.8",screen:"1125x2436 3.0x"),
        Self(name:"iPhone 13 mini",os:"iOS 17.2",screen:"1080x2340 3.0x"),
        Self(name:"iPad Air 4th Gen",os:"iPadOS 14.8",screen:"1640x2360 2.0x"),
        Self(name:"iPhone 11",os:"iOS 16.4",screen:"828x1792 2.0x"),
        Self(name:"iPhone 12 mini",os:"iOS 17.1",screen:"1080x2340 3.0x"),
        Self(name:"iPad Air Pro 11-inch",os:"iPadOS 17.4",screen:"2388x1668 2.0x"),
        Self(name:"iPhone XR",os:"iOS 13.7",screen:"828x1792 2.0x"),
        Self(name:"iPad (9th generation)",os:"iPadOS 17.3",screen:"1620x2160 2.0x"),
        Self(name:"Samsung Galaxy S24 Ultra",os:"Android 14",screen:"xxhdpi 450dpi 1440x3120"),
        Self(name:"Google Pixel 8 Pro",os:"Android 14",screen:"xxhdpi 430dpi 1344x2992"),
        Self(name:"Xiaomi 13 Pro",os:"Android 13",screen:"xxhdpi 460dpi 1440x3200"),
        Self(name:"OnePlus 12",os:"Android 14",screen:"xxhdpi 450dpi 1440x3168"),
        Self(name:"Samsung Galaxy S21 Ultra",os:"Android 13",screen:"xxhdpi 460dpi 1440x3200"),
        Self(name:"Google Pixel 6",os:"Android 12",screen:"xxhdpi 420dpi 1080x2400"),
        Self(name:"Realme GT Master Edition",os:"Android 13",screen:"xxhdpi 400dpi 1080x2400"),
        Self(name:"Poco F3",os:"Android 11",screen:"xxhdpi 420dpi 1080x2400"),
        Self(name:"Sony Xperia 1 V",os:"Android 14",screen:"xxxhdpi 560dpi 1644x3840"),
        Self(name:"Motorola Edge 30 Pro",os:"Android 13",screen:"xxhdpi 400dpi 1080x2400"),
        Self(name:"Samsung Galaxy A54",os:"Android 14",screen:"xxhdpi 400dpi 1080x2340"),
        Self(name:"Redmi Note 11 Pro",os:"Android 12",screen:"xxhdpi 420dpi 1080x2400"),
        Self(name:"Asus ROG Phone 6",os:"Android 13",screen:"xxhdpi 420dpi 1080x2448"),
        Self(name:"Nokia 8",os:"Android 10",screen:"xxhdpi 380dpi 1440x2560"),
        Self(name:"Huawei P60 Pro",os:"Android 13 (EMUI)",screen:"xxhdpi 430dpi 1220x2700"),
        Self(name:"LG G7 ThinQ",os:"Android 9",screen:"xxhdpi 450dpi 1440x3120"),
        Self(name:"Nothing Phone (2)",os:"Android 14",screen:"xxhdpi 400dpi 1080x2412"),
        Self(name:"Samsung Galaxy Z Fold 4",os:"Android 13",screen:"xhdpi 350dpi 1812x2176"),
        Self(name:"OnePlus 9",os:"Android 12",screen:"xxhdpi 420dpi 1080x2400"),
        Self(name:"Google Pixel 7a",os:"Android 14",screen:"xxhdpi 400dpi 1080x2400"),
        Self(name:"Samsung Galaxy S24",os:"Android 14",screen:"xxhdpi 450dpi 1440x3120"),
        Self(name:"Poco F3 GT",os:"Android 13",screen:"xxhdpi 420dpi 1080x2400"),
        Self(name:"Vivo V29",os:"Android 14",screen:"xxhdpi 460dpi 1440x3200"),
        Self(name:"Xiaomi K30 Ultra",os:"Android 13",screen:"xxhdpi 450dpi 1440x3200"),
        Self(name:"Oppo Find N3",os:"Android 14",screen:"xxhdpi 430dpi 1440x3168"),
        Self(name:"Samsung Galaxy S20 FE",os:"Android 13",screen:"xxhdpi 400dpi 1080x2400"),
    ]
    var valid: Bool {
        func safe(_ value:String) -> Bool {
            !value.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty &&
            value.utf8.count <= 80 && !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
        }
        return safe(name) && name != Self.standard.name && safe(os) && safe(screen) &&
            screen.range(of:#"^([a-z]+dpi [0-9]{2,4}dpi )?[1-9][0-9]{2,3}x[1-9][0-9]{2,3}( [1-9](\.[0-9]{1,2})?x)?$"#,options:.regularExpression) != nil
    }
    var encoded: String {
        guard valid, let data = try? JSONEncoder().encode(self) else { return Self.standard.name }
        return String(decoding:data,as:UTF8.self)
    }
    static func restore(_ value:String?) -> Self {
        if value == duo.name { return duo }
        if value == "iPhone 15 Pro" { return Self(name:"iPhone 15 Pro",os:"iOS",screen:"852x393 3.0x") }
        guard let value, value.utf8.count <= 1024,
              let model = try? JSONDecoder().decode(Self.self,from:Data(value.utf8)), model.valid else { return standard }
        return model
    }
}

enum LoginCodeFailure: String, Error {
    case unavailable = "MAX отключил вход по телефону для этого подключения. Запрос кода не отправлен."
    case malformed = "Не удалось проверить доступность входа по телефону. Запрос кода не отправлен."
    case denied = "MAX вернул ошибку при запросе кода (A17-E). Причина не распознана."
    case notFound = "MAX ответил «не найдено» на запрос кода (A17-N)."
    case inconsistent = "Не удалось подтвердить запрос кода: ответ MAX неоднозначен (A17-R). Перед новой попыткой проверьте сообщения MAX и SMS."
    case limited = "MAX сообщил о слишком частых запросах. Подождите перед следующей попыткой."
    case invalidPhone = "MAX сообщил, что номер указан неверно. Проверьте страну и номер."
    case verification = "MAX требует дополнительную проверку. Откройте официальный клиент MAX."

    // A success-shaped reply with an error member is not a successful challenge.
    // Only keep a known refusal when it does not conflict with a challenge.
    static func unexpectedAcknowledgement(_ fields: Fields) -> Self {
        guard fields["token"] == nil || fields["token"] is NSNull,
              let error = fields["error"] as? String,
              !error.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .inconsistent }
        let known = refusal(fields)
        return known == .denied ? .inconsistent : known
    }

    // Match only recognizable descriptions. Never persist or display arbitrary
    // server text, which can contain a phone number, challenge or link.
    static func refusal(_ fields: Fields) -> Self {
        for key in ["localizedMessage", "title", "message"] {
            guard let text = fields[key] as? String, text.utf8.count <= 1024 else { continue }
            let reason = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !reason.hasPrefix("key:") else { continue }
            if ["слишком много попыток", "слишком много запросов", "слишком часто", "too many requests", "too many attempts"].contains(where: reason.hasPrefix) { return .limited }
            if ["неверный номер телефона", "некорректный номер телефона", "invalid phone number"].contains(where: reason.hasPrefix) { return .invalidPhone }
            if ["пройдите проверку", "подтвердите, что вы не робот", "captcha required"].contains(where: reason.hasPrefix) { return .verification }
        }
        return .denied
    }
}
