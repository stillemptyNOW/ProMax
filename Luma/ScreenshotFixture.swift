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
        ["id":104,"time":time+180000,"sender":1,"text":"Скриншот сделан на симуляторе iPhone."],
        ["id":105,"time":time+240000,"sender":2,"text":"Готово!"]
    ]

    private static func response(_ op: Int, _ data: Fields?) throws -> Fields {
        switch op {
        case 17: return ["token":"preview-challenge"]
        case 18: return ["tokenAttrs":["LOGIN":["token":"preview-only"]]]
        case 19:
            let contacts: [Fields] = [
                ["id":1, "names":[["type":"ONEME","name":"Демо Пользователь"] as Fields]],
                ["id":2, "names":[["type":"ONEME","name":"Алиса (демо)"] as Fields]],
                ["id":3, "names":[["type":"ONEME","name":"Миша (демо)"] as Fields]]
            ]
            let chats: [Fields] = [
                ["id":41,"type":"DIALOG","participants":["1":true,"2":true] as Fields,
                 "lastMessage":["text":"Готово!","time":time+240000] as Fields,"newMessages":2],
                ["id":42,"title":"Команда (демо)","type":"CHAT",
                 "lastMessage":["text":"Встреча в пятницу","time":time+60000] as Fields,"newMessages":4,"muted":true],
                ["id":43,"type":"DIALOG","participants":["1":true,"3":true] as Fields,
                 "lastMessage":["text":"Спасибо за помощь!","time":time] as Fields],
                ["id":44,"title":"Заметки (демо)","type":"CHAT",
                 "lastMessage":["text":"Список дел на неделю","time":time-60000] as Fields]
            ]
            return ["profile":["contact":["id":1]],"contacts":contacts,"chats":chats]
        case 32:
            guard let ids = data?["contactIds"] as? [Int], ids.count == 1, let id = ids.first else { throw WireError.malformed }
            let names = [1:"Демо Пользователь",2:"Алиса (демо)",3:"Миша (демо)"]
            guard let name = names[id] else { return ["contacts":[Fields]()] }
            return ["contacts":[["id":id,"registrationTime":1750000000000,
                                 "names":[["type":"ONEME","name":name] as Fields]] as Fields]]
        case 49:
            return ["messages":data?["chatId"] as? Int == 41 ? rows : [Fields]()]
        case 79: return ["history":[Fields]()]
        default: throw WireError.malformed
        }
    }
    #endif
}
