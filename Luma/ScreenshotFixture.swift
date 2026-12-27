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

    // Synthetic local archive only. Never read or alter an account's actual
    // keychain archive while running an interface fixture.
    static var nativeListArchiveIDs:Set<Int> {
        #if DEBUG && targetEnvironment(simulator)
        guard scenario == .chats || scenario == .incomingCall else { return [] }
        return [47,48,49]
        #else
        return []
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
            if scenario == .loginRecovery {
                let script = RecoveryLoginFixture()
                session.fixture = { try script.reply($0,$1) }
            } else {
                session.fixture = response
            }
            session.handshakeFixture = { ["location":"RU","reg-country-code":["BY","KZ"]] }
            if scenario == .loading { session.stage = .syncing; session.busy = true }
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
    private enum Scenario: String {
        case login, loginRecovery, loading, chats, incomingCall, offline
        case nativeCallIncoming, nativeCallOutgoing, nativeCallActive
    }
    // Per-session script for the real Access flow. It never advances the UI or
    // writes to Keychain; MaxSession must consume the replies itself. Available
    // only in Debug on the simulator. Unexpected auth requests fail closed.
    private final class RecoveryLoginFixture {
        private enum Step { case refuse, request, wrongCode, correctCode, interruptSync, retrySync, finished }
        private var step: Step = .refuse

        func reply(_ op: Int, _ data: Fields?) throws -> Fields {
            switch (step,op) {
            case (.refuse,17), (.request,17):
                guard data?["phone"] as? String == "+70000000000",
                      data?["type"] as? String == "START_AUTH" else { throw WireError.malformed }
                if step == .refuse {
                    step = .request
                    return ["error":"synthetic.refusal","message":"private-fixture-marker"]
                }
                step = .wrongCode
                return ["token":"qa-challenge"]
            case (.wrongCode,18), (.correctCode,18):
                guard data?["token"] as? String == "qa-challenge",
                      data?["authTokenType"] as? String == "CHECK_CODE" else { throw WireError.malformed }
                if step == .wrongCode {
                    guard data?["verifyCode"] as? String == "111111" else { throw WireError.malformed }
                    step = .correctCode
                    return ["error":"synthetic.invalid-code"]
                }
                guard data?["verifyCode"] as? String == "222222" else { throw WireError.malformed }
                step = .interruptSync
                return ["tokenAttrs":["LOGIN":["token":"qa-pending"]]]
            case (.interruptSync,19), (.retrySync,19):
                guard data?["token"] as? String == "qa-pending" else { throw WireError.malformed }
                if step == .interruptSync {
                    step = .retrySync
                    throw WireError.disconnected
                }
                step = .finished
                return try ScreenshotFixture.response(19,data)
            case (.finished,_) where ![6,17,18,19,23,115].contains(op):
                return try ScreenshotFixture.response(op,data)
            default: throw WireError.malformed
            }
        }
    }

    private static let scenario: Scenario? = {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "--promax-preview"),
              args.indices.contains(index + 1) else { return nil }
        return Scenario(rawValue: args[index + 1])
    }()

    private static let time = 1767268800000
    // Fictional, everyday messages; enough history to exercise the intrinsic
    // bubble layout, grouped tails, quote author and both server receipt states.
    private static let rows: [Fields] = [
        // Extra fictional history fills the viewport, so a genuine
        // translucent navigation surface can show scrolled content beneath it.
        ["id":96,"time":time-390000,"sender":2,"text":"Всё в силе на сегодня?"],
        ["id":97,"time":time-345000,"sender":1,"text":"Да, давай как договорились."],
        ["id":98,"time":time-300000,"sender":2,"text":"Отлично :)"],
        ["id":99,"time":time-220000,"sender":2,"text":"Я буду дома."],
        ["id":100,"time":time-170000,"sender":1,"text":"Напишу, когда поеду."],
        ["id":101,"time":time,"sender":2,"text":"Привет! Ты уже вышел?"],
        ["id":102,"time":time+30000,"sender":1,"text":"Привет :)"],
        ["id":103,"time":time+40000,"sender":1,"text":"Да, еду"],
        ["id":104,"time":time+60000,"sender":2,"text":"Не спеши"],
        ["id":105,"time":time+70000,"sender":2,"text":"Я как раз чай поставила"],
        ["id":106,"time":time+100000,"sender":1,"text":"По дороге заберу заказ"],
        ["id":107,"time":time+140000,"sender":2,"text":"Хорошо"],
        ["id":108,"time":time+160000,"sender":2,"text":"Напиши, когда будешь рядом"],
        ["id":109,"time":time+200000,"sender":1,"text":"Буду минут через пять",
         "link":["type":"REPLY","chatId":41,"message":["id":108,"sender":2,"text":"Напиши, когда будешь рядом"] as Fields] as Fields],
        ["id":110,"time":time+235000,"sender":2,"text":"Окей"],
        ["id":111,"time":time+280000,"sender":1,"text":"Я уже возле дома"],
        ["id":112,"time":time+320000,"sender":2,"text":"Сейчас выйду"],
        ["id":113,"time":time+330000,"sender":2,"text":"Подожди у входа"],
        ["id":114,"time":time+350000,"sender":1,"text":"Хорошо, жду"],
        ["id":115,"time":time+380000,"sender":1,"text":"До встречи!"]
    ]

    private static let richRows: [Fields] = [
        ["id":201,"time":time,"sender":4,"text":"Как тебе этот вид?"],
        ["id":202,"time":time+60000,"sender":1,"text":""],
        ["id":203,"time":time+120000,"sender":4,"text":""],
        ["id":204,"time":time+180000,"sender":1,"text":""],
        ["id":205,"time":time+240000,"sender":4,"text":"Планы на неделю.pdf"],
        ["id":206,"time":time+300000,"sender":1,"text":"https://example.invalid/demo"],
        ["id":207,"time":time+360000,"sender":4,"text":"Пропущенный звонок"],
        ["id":208,"time":time+420000,"sender":4,"text":"Запрос E2EE"]
    ]

    // The same exact simulator-only protocol fixture is directly exercised
    // by the regression test through MaxSession.authenticate/history. No
    // production or non-simulator response path is added.
    static func response(_ op: Int, _ data: Fields?) throws -> Fields {
        switch op {
        case 17: return ["token":"preview-challenge"]
        case 18: return ["tokenAttrs":["LOGIN":["token":"preview-only"]]]
        case 19:
            let contacts: [Fields] = [
                ["id":1, "names":[["type":"ONEME","name":"Алекс"] as Fields]],
                ["id":2, "names":[["type":"ONEME","name":"Алиса"] as Fields]],
                ["id":3, "names":[["type":"ONEME","name":"Миша"] as Fields]],
                ["id":4, "names":[["type":"ONEME","name":"Саша"] as Fields]],
                ["id":5, "names":[["type":"ONEME","name":"Лена"] as Fields]]
            ]
            let chats: [Fields] = [
                ["id":41,"type":"DIALOG","participants":["1":time+380000,"2":time+300000] as Fields,
                 "lastMessage":["text":"До встречи!","time":time+380000] as Fields,"newMessages":2],
                ["id":42,"title":"Команда","type":"CHAT",
                 "lastMessage":["text":"Встреча в пятницу","time":time+60000] as Fields,"newMessages":4,"muted":true],
                ["id":43,"type":"DIALOG","participants":["1":true,"3":true] as Fields,
                 "lastMessage":["text":"Спасибо за помощь!","time":time] as Fields],
                ["id":44,"title":"Заметки","type":"CHAT",
                 "lastMessage":["text":"Список дел на неделю","time":time-60000] as Fields],
                ["id":45,"title":"Саша","type":"DIALOG","participants":["1":time+420000,"4":time+210000] as Fields,
                 "lastMessage":["text":"Запрос E2EE","time":time+420000] as Fields,"newMessages":1],
                ["id":46,"title":"Новости","type":"CHANNEL",
                 "lastMessage":["text":"Новый пост","time":time+120000] as Fields,"newMessages":6],
                ["id":47,"title":"Старые проекты","type":"CHAT",
                 "lastMessage":["text":"Проект завершён","time":time-720000] as Fields,"newMessages":0],
                ["id":48,"type":"DIALOG","participants":["1":time-740000,"5":time-750000] as Fields,
                 "lastMessage":["text":"До встречи!","time":time-740000] as Fields,"newMessages":0],
                ["id":49,"title":"Объявления","type":"CHANNEL",
                 "lastMessage":["text":"Последний пост","time":time-780000] as Fields,"newMessages":0]
            ]
            return ["profile":["contact":["id":1]],"contacts":contacts,"chats":chats]
        case 32:
            guard let ids = data?["contactIds"] as? [Int], ids.count == 1, let id = ids.first else { throw WireError.malformed }
            let names = [1:"Алекс",2:"Алиса",3:"Миша",4:"Саша",5:"Лена"]
            guard let name = names[id] else { return ["contacts":[Fields]()] }
            return ["contacts":[["id":id,"registrationTime":1750000000000,
                                 "names":[["type":"ONEME","name":name] as Fields]] as Fields]]
        case 272:
            guard NativeFolderWire.validRequest(op,payload:data ?? [:]) else { throw WireError.malformed }
            func folder(_ id:String,_ title:String,_ filters:[Int]) -> Fields {
                ["id":id,"title":title,"include":[Int](),"filters":filters,"options":[Int](),"favorites":[Int]()]
            }
            let folders=[
                folder(NativeServerFolder.allID,"Все",[]),
                folder("preview-dialogs","Личные",[4]),
                folder("preview-groups","Группы",[3]),
                folder("preview-channels","Каналы",[2])
            ]
            return ["folders":folders,"foldersOrder":[NativeServerFolder.allID,"preview-dialogs","preview-groups","preview-channels"],"folderSync":1]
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
