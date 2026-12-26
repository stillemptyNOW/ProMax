#if DEBUG && targetEnvironment(simulator)
import SwiftUI

// Explicitly synthetic UI concepts. These are not attachment playback or
// encryption implementation, are never included in Release, and do not send.
enum RichScreenshotDemo {
    static let chatID = 45
    static let contactID = 4
    enum Media {
        case photo, voice, sticker, video, file, missedCall, consent
    }

    static func media(chat: Int, id: String) -> Media? {
        guard ScreenshotFixture.active, chat == chatID else { return nil }
        switch id {
        case "201": return .photo
        case "202": return .voice
        case "203": return .sticker
        case "204": return .video
        case "205": return .file
        case "207": return .missedCall
        case "208": return .consent
        default: return nil
        }
    }

    static func kind(_ chat: Int) -> String? {
        switch chat {
        case 41,43,45: return "Личный чат · демо"
        case 42,44: return "Группа · демо"
        case 46: return "Канал · демо"
        default: return nil
        }
    }
}

private struct DemoMountain: Shape {
    let second: Bool
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var path = Path()
        path.move(to: CGPoint(x: 0, y: h))
        path.addLine(to: CGPoint(x: 0, y: h * (second ? 0.58 : 0.76)))
        path.addLine(to: CGPoint(x: w * 0.31, y: h * (second ? 0.23 : 0.52)))
        path.addLine(to: CGPoint(x: w * 0.51, y: h * (second ? 0.58 : 0.67)))
        path.addLine(to: CGPoint(x: w * 0.77, y: h * (second ? 0.34 : 0.43)))
        path.addLine(to: CGPoint(x: w, y: h * (second ? 0.69 : 0.75)))
        path.addLine(to: CGPoint(x: w, y: h))
        path.closeSubpath()
        return path
    }
}

// Original procedural illustration, not a downloaded photograph.
private struct DemoLandscape: View {
    var video = false
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red:0.19,green:0.23,blue:0.52),Color(red:0.95,green:0.46,blue:0.29)], startPoint: .top, endPoint: .bottom)
            Circle().fill(Color(red:1,green:0.75,blue:0.39)).frame(width: 45, height: 45).offset(x: 55, y: -16)
            DemoMountain(second:true).fill(Color(red:0.24,green:0.27,blue:0.40))
            DemoMountain(second:false).fill(Color(red:0.08,green:0.14,blue:0.23))
            if video {
                Image(systemName:"play.circle.fill").font(.system(size:44)).foregroundStyle(.white.opacity(0.9))
            }
        }
        .frame(height: 106)
        .clipShape(RoundedRectangle(cornerRadius:12))
        .accessibilityLabel("Синтетическая иллюстрация гор")
    }
}

struct RichDemoMediaCard: View {
    let kind: RichScreenshotDemo.Media
    private var title: String {
        switch kind {
        case .photo: return "Фото · макет"
        case .voice: return "Голосовое · макет"
        case .sticker: return "Стикер · макет"
        case .video: return "Видео · макет"
        case .file: return "Файл · макет"
        case .missedCall: return "Пропущенный звонок · макет"
        case .consent: return "E2EE · запрос согласия"
        }
    }

    private var captureIdentifier: String {
        switch kind {
        case .photo: return "rich-card-photo"
        case .voice: return "rich-card-voice"
        case .sticker: return "rich-card-sticker"
        case .video: return "rich-card-video"
        case .file: return "rich-card-file"
        case .missedCall: return "rich-card-missedCall"
        case .consent: return "rich-card-consent"
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:7) {
            Text(title).font(.caption.bold())
            switch kind {
            case .photo:
                DemoLandscape()
                Text("Синтетическая иллюстрация").font(.caption2)
            case .voice:
                HStack(spacing:7) {
                    Image(systemName:"play.circle.fill").font(.system(size:29))
                    HStack(spacing:3) {
                        ForEach(0..<24,id:\.self) { i in
                            Capsule().fill(Color.primary.opacity(i < 7 ? 0.9 : 0.45))
                                .frame(width:3,height:CGFloat(6 + ((i*11+5)%27)))
                        }
                    }
                    Text("0:12").font(.caption.monospacedDigit())
                }
                Text("Воспроизведение не подключено").font(.caption2)
            case .sticker:
                Text("🦊").font(.system(size:62))
            case .video:
                DemoLandscape(video:true)
                HStack { Text("0:24"); Spacer(); Text("Воспроизведение не подключено") }.font(.caption2)
            case .file:
                HStack {
                    Image(systemName:"doc.fill").font(.system(size:33))
                    VStack(alignment:.leading,spacing:3) {
                        Text("Список_дел_демо.pdf").font(.subheadline.bold()).lineLimit(1)
                        Text("PDF · 128 КБ · без загрузки").font(.caption2)
                    }
                }
            case .missedCall:
                Label("Пропущен аудиозвонок",systemImage:"phone.down.fill").foregroundStyle(.red)
            case .consent:
                Label("Шифрование не установлено",systemImage:"lock.open").font(.headline)
                Text("Для защищённого чата потребуется согласие обеих сторон и проверка ключей. Это макет, а не защищённая сессия.").font(.caption)
                HStack {
                    Button("Отклонить") {}.buttonStyle(.bordered)
                    Button("Принять") {}.buttonStyle(.borderedProminent)
                }.disabled(true)
            }
        }
        .frame(maxWidth:255,alignment:.leading)
        .padding(9)
        .background(Color.primary.opacity(0.06),in:RoundedRectangle(cornerRadius:12))
        // Preserve the label's children while giving capture tests the bounds
        // of the entire synthetic card, not merely its title.
        .accessibilityElement(children:.contain)
        .accessibilityIdentifier(captureIdentifier)
    }
}

struct RichDemoContactHeader: View {
    var body: some View {
        VStack(spacing:10) {
            ZStack {
                Circle().stroke(AngularGradient(colors:[.pink,.indigo,.cyan,.pink],center:.center),lineWidth:3)
                    .frame(width:106,height:106)
                Circle().fill(LinearGradient(colors:[.indigo,.purple],startPoint:.topLeading,endPoint:.bottomTrailing))
                    .frame(width:94,height:94)
                Text("С").font(.system(size:48,weight:.semibold,design:.rounded)).foregroundStyle(.white)
            }.accessibilityLabel("Демо аватар, кольцо истории (макет)")
            Text("Аватар и история · макет").font(.caption).foregroundStyle(.orange)
        }.frame(maxWidth:.infinity)
    }
}

struct RichDemoContactDetails: View {
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            LabeledContent("О себе",value:"Люблю музыку и путешествия (демо)")
            LabeledContent("Номер",value:"+0 000 000-00-00")
            Text("Все данные синтетические. Аватар, история, био и номер — макет.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

struct RichDemoArchive: View {
    var body: some View {
        List {
            Section {
                Label("Архив чатов · макет",systemImage:"archivebox").proMaxRow()
                Text("Это демонстрация интерфейса. Архивирование чатов MAX ещё не подключено.")
                    .font(.footnote).foregroundStyle(.secondary).proMaxRow()
            }
            Section("Синтетические записи") {
                row("Старые проекты","Группа · демо","Проект завершён","person.2.fill")
                row("Планы на лето","Личный чат · демо","До встречи!","person.fill")
                row("Объявления","Канал · демо","Последний пост","megaphone.fill")
            }
        }.proMaxList().proMaxBars().navigationTitle("Архив чатов")
    }
    private func row(_ title: String,_ type: String,_ message: String,_ symbol: String) -> some View {
        HStack(spacing:12) {
            Image(systemName:symbol).foregroundStyle(.indigo).frame(width:46,height:46)
                .background(.indigo.opacity(0.15),in:Circle())
            VStack(alignment:.leading,spacing:4) {
                Text(title).font(.headline)
                Text(type).font(.caption)
                Text(message).font(.subheadline).foregroundStyle(.secondary)
            }
        }.proMaxRow()
    }
}
#endif
