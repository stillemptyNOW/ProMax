import SwiftUI

// The fixture is opt-in and exists only in DEBUG simulator builds. Never use a
// real account, saved login, profile, or network request for interface captures.
enum ScreenshotFixture {
    static var active: Bool {
        #if DEBUG && targetEnvironment(simulator)
        return scenario != nil
        #else
        return false
        #endif
    }

    // Select the actual theme for CI capture without changing persisted preferences.
    static var appearanceOverride: NativeAppearance? {
        #if DEBUG && targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        guard active, let index = args.firstIndex(of:"--promax-preview-theme"),
              args.indices.contains(index + 1), args[index + 1] == "oled" else { return nil }
        return .oled
        #else
        return nil
        #endif
    }

    @MainActor static func makeSession() -> MaxSession {
        let session = MaxSession()
        #if DEBUG && targetEnvironment(simulator)
        if let scenario {
            session.fixture = response
            if scenario == .offline { session.stage = .offline }
        }
        #endif
        return session
    }

    @MainActor static func prepareAccess(_ session: MaxSession) async {
        #if DEBUG && targetEnvironment(simulator)
        if let scenario {
            if scenario == .offline {
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                session.issue = "Не удалось подключиться к MAX или получить данные сессии. Попробуйте ещё раз."
            } else if (scenario == .chats || scenario == .incomingCall) && session.stage == .initial {
                // Both authentication requests are intercepted by the fixture.
                await session.authenticate("0000000")
                await session.authenticate("preview")
            }
            return
        }
        #endif
        if session.stage == .initial { await session.authenticate() }
    }

    @MainActor static func presentCall(_ session: MaxSession) async {
        #if DEBUG && targetEnvironment(simulator)
        if scenario == .incomingCall {
            // Wait for the real tab view to be mounted before presenting its alert.
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            _ = session.callInbox.start(["conversationId":"preview-call", "callerId":2])
        }
        #endif
    }

    #if DEBUG && targetEnvironment(simulator)
    private enum Scenario: String { case login, chats, incomingCall, offline }
    private static let scenario: Scenario? = {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "--promax-preview"),
              args.indices.contains(index + 1) else { return nil }
        return Scenario(rawValue: args[index + 1])
    }()

    private static let time = 1767268800000
    private static let rows: [Fields] = [
        ["id":101,"time":time,"sender":2,"text":"Привет! Это демонстрационный чат."],
        ["id":102,"time":time+60000,"sender":1,"text":"Проверяем новый интерфейс ProMax."],
        ["id":103,"time":time+120000,"sender":2,"text":"Все сообщения здесь вымышленные."],
        ["id":104,"time":time+180000,"sender":1,"text":"Скриншот сделан на симуляторе iPhone.",
         "link":["message":["text":"Все сообщения здесь вымышленные."] as Fields] as Fields],
        ["id":105,"time":time+240000,"sender":2,"text":"Готово!"],
        ["id":106,"time":time+250000,"sender":2,"text":"До встречи!"]
    ]

    private static let richRows: [Fields] = [
        ["id":201,"time":time,"sender":4,"text":"Демо фото"],
        ["id":202,"time":time+60000,"sender":1,"text":"Демо голосовое сообщение"],
        ["id":203,"time":time+120000,"sender":4,"text":"Демо стикер"],
        ["id":204,"time":time+180000,"sender":1,"text":"Демо видео"],
        ["id":205,"time":time+240000,"sender":4,"text":"Демо документ"],
        ["id":206,"time":time+300000,"sender":1,"text":"https://example.invalid/demo"],
        ["id":207,"time":time+360000,"sender":4,"text":"Демо события звонка"],
        ["id":208,"time":time+420000,"sender":4,"text":"Предложение защиты (демо)"]
    ]

    private static func response(_ op: Int, _ data: Fields?) throws -> Fields {
        switch op {
        case 17: return ["token":"preview-challenge"]
        case 18: return ["tokenAttrs":["LOGIN":["token":"preview-only"]]]
        case 19:
            let contacts: [Fields] = [
                ["id":1, "names":[["type":"ONEME","name":"Демо Пользователь"] as Fields]],
                ["id":2, "names":[["type":"ONEME","name":"Алиса (демо)"] as Fields]],
                ["id":3, "names":[["type":"ONEME","name":"Миша (демо)"] as Fields]],
                ["id":4, "names":[["type":"ONEME","name":"Саша (демо)"] as Fields]]
            ]
            let chats: [Fields] = [
                ["id":41,"type":"DIALOG","participants":["1":true,"2":true] as Fields,
                 "lastMessage":["text":"До встречи!","time":time+250000] as Fields,"newMessages":2],
                ["id":42,"title":"Команда (демо)","type":"CHAT",
                 "lastMessage":["text":"Встреча в пятницу","time":time+60000] as Fields,"newMessages":4,"muted":true],
                ["id":43,"type":"DIALOG","participants":["1":true,"3":true] as Fields,
                 "lastMessage":["text":"Спасибо за помощь!","time":time] as Fields],
                ["id":44,"title":"Заметки (демо)","type":"CHAT",
                 "lastMessage":["text":"Список дел на неделю","time":time-60000] as Fields],
                ["id":45,"title":"Саша · медиа (демо)","type":"DIALOG","participants":["1":true,"4":true] as Fields,
                 "lastMessage":["text":"Предложение защиты (демо)","time":time+420000] as Fields,"newMessages":1],
                ["id":46,"title":"Новости (демо)","type":"CHANNEL",
                 "lastMessage":["text":"Новый пост","time":time+120000] as Fields,"newMessages":6]
            ]
            return ["profile":["contact":["id":1]],"contacts":contacts,"chats":chats]
        case 32:
            guard let ids = data?["contactIds"] as? [Int], ids.count == 1, let id = ids.first else { throw WireError.malformed }
            let names = [1:"Демо Пользователь",2:"Алиса (демо)",3:"Миша (демо)",4:"Саша (демо)"]
            guard let name = names[id] else { return ["contacts":[Fields]()] }
            return ["contacts":[["id":id,"registrationTime":1750000000000,
                                 "names":[["type":"ONEME","name":name] as Fields]] as Fields]]
        case 49:
            let id = data?["chatId"] as? Int
            return ["messages":id == 41 ? rows : id == RichScreenshotDemo.chatID ? richRows : [Fields]()]
        case 79:
            let item: Fields = ["id":301,"time":time+360000,"sender":4,
                                "attaches":[["_type":"CALL","duration":0,"hangupType":"MISSED"] as Fields]]
            return ["history":[["message":item] as Fields]]
        default: throw WireError.malformed
        }
    }
    #endif
}
