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
        case 41,43,45: return "Личный чат"
        case 42,44: return "Группа"
        case 46: return "Канал"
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

// Original procedural landscape, not a real or downloaded person/photo.
// One simple composition can fill either the photo or round-video mask.
private struct DemoLandscape: View {
    var body: some View {
        GeometryReader { g in
            ZStack {
                LinearGradient(colors:[Color(red:0.14,green:0.23,blue:0.35),
                                       Color(red:0.64,green:0.57,blue:0.52),
                                       Color(red:0.32,green:0.42,blue:0.48)],startPoint:.top,endPoint:.bottom)
                Circle().fill(Color(red:0.95,green:0.80,blue:0.64))
                    .frame(width:g.size.width*0.16,height:g.size.width*0.16)
                    .offset(x:g.size.width*0.24,y:-g.size.height*0.20)
                DemoMountain(second:true).fill(Color(red:0.24,green:0.36,blue:0.41))
                DemoMountain(second:false).fill(Color(red:0.09,green:0.20,blue:0.24))
                VStack {
                    Spacer()
                    LinearGradient(colors:[Color(red:0.31,green:0.44,blue:0.48).opacity(0.58),
                                           Color(red:0.05,green:0.15,blue:0.19)],
                                   startPoint:.top,endPoint:.bottom)
                        .frame(height:g.size.height*0.26)
                }
            }
        }
        .accessibilityLabel("Иллюстрация гор и озера")
    }
}

// Keep the procedural waveform arithmetic separate from the SwiftUI builder.
// This is the same 43-bar DEBUG-only sample pattern, never real metering.
private enum DemoWaveformDrawing {
    static func bars(in size: CGSize) -> [CGRect] {
        let count: Int = 43
        let step: CGFloat = size.width / CGFloat(count)
        let barWidth: CGFloat = max(1.0, step - 1.6)
        var result: [CGRect] = []
        result.reserveCapacity(count)
        for i in 0..<count {
            let linear: Int = i * 17
            let quadratic: Int = i * i * 3
            let sample: CGFloat = CGFloat(3 + (linear + quadratic) % 23)
            let height: CGFloat = min(size.height, max(2.0, sample))
            let x: CGFloat = CGFloat(i) * step
            let y: CGFloat = (size.height - height) / 2.0
            result.append(CGRect(x: x, y: y, width: barWidth, height: height))
        }
        return result
    }

    static func draw(in context: GraphicsContext, size: CGSize) {
        let shading: GraphicsContext.Shading = .color(Color.white.opacity(0.76))
        for rect in bars(in: size) {
            let path = Path(roundedRect: rect, cornerRadius: 1.5)
            context.fill(path, with: shading)
        }
    }
}

private struct DemoVoiceWaveform: View {
    let width: CGFloat
    var body: some View {
        Canvas { context, size in DemoWaveformDrawing.draw(in: context, size: size) }
            .frame(width: width, height: 27)
            .accessibilityHidden(true)
    }
}

// These are DEBUG-only media design scenes. A single fixture header labels
// the conversation; do not repeat demo captions or draw fake transport state.
struct RichDemoMediaCard: View {
    let kind: RichScreenshotDemo.Media
    let width: CGFloat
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

    private var captureLabel: String {
        switch kind {
        case .photo: return "Иллюстрация гор и озера"
        case .voice: return "Голосовое сообщение"
        case .sticker: return "Стикер лисы"
        case .video: return "Видеокружок"
        case .file: return "Планы_на_неделю.pdf"
        case .missedCall: return "Пропущенный звонок"
        case .consent: return "Запрос E2EE"
        }
    }

    var body: some View {
        Group {
            switch kind {
            case .photo: photo
            case .voice: voice
            case .sticker: Text("🦊").font(.system(size:72)).padding(3).accessibilityLabel("Стикер лисы")
            case .video: roundVideo
            case .file: file
            case .missedCall:
                Label("Пропущенный звонок",systemImage:"phone.down.fill")
                    .font(.subheadline.weight(.medium)).foregroundStyle(.red)
                    .padding(.vertical,4)
            case .consent: consent
            }
        }
        .accessibilityElement(children:.contain)
        .accessibilityLabel(Text(captureLabel))
        .accessibilityIdentifier(captureIdentifier)
    }

    private var photo: some View {
        let w = min(224,width)
        return DemoLandscape().frame(width:w,height:w*0.66)
            .clipShape(RoundedRectangle(cornerRadius:10,style:.continuous))
    }

    private var voice: some View {
        let waveformWidth: CGFloat = min(146.0, max(45.0, width - 48.0))
        return HStack(spacing: 9) {
            Image(systemName: "play.fill").font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.black).frame(width: 36, height: 36).background(Color.white, in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                DemoVoiceWaveform(width: waveformWidth)
                Text("0:12").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .accessibilityLabel("Голосовое сообщение, 12 секунд, воспроизведение недоступно")
    }

    private var roundVideo: some View {
        let diameter = min(174,width)
        return ZStack {
            DemoLandscape().clipShape(Circle())
            Image(systemName:"play.fill").font(.system(size:24,weight:.semibold))
                .foregroundStyle(.white).frame(width:44,height:44).background(.black.opacity(0.56),in:Circle())
            VStack {
                Spacer()
                Text("0:24").font(.caption2.monospacedDigit()).foregroundStyle(.white)
                    .padding(.horizontal,7).padding(.vertical,4).background(.black.opacity(0.60),in:Capsule())
                    .padding(.bottom,10)
            }
        }.frame(width:diameter,height:diameter).clipShape(Circle())
            .overlay { Circle().strokeBorder(.white.opacity(0.22),lineWidth:0.8) }
            .accessibilityLabel("Видеокружок, 24 секунды, воспроизведение недоступно")
    }

    private var file: some View {
        HStack(spacing:9) {
            Image(systemName:"doc.fill").font(.system(size:19,weight:.medium))
                .foregroundStyle(Color.black).frame(width:36,height:36).background(Color.white,in:Circle())
            VStack(alignment:.leading,spacing:3) {
                Text("Планы_на_неделю.pdf").font(.subheadline.weight(.semibold))
                    .lineLimit(2).fixedSize(horizontal:false,vertical:true)
                Text("PDF · 128 КБ").font(.caption2).foregroundStyle(.secondary)
            }
        }.padding(.vertical,3)
            .accessibilityLabel("Планы на неделю, PDF, 128 КБ, загрузка недоступна")
    }

    private var consent: some View {
        VStack(alignment:.leading,spacing:7) {
            Label("Запрос E2EE",systemImage:"lock.open").font(.subheadline.weight(.semibold))
            Text("Шифрование не установлено.").font(.caption).foregroundStyle(.secondary)
            HStack(spacing:8) {
                Button("Отклонить") {}.buttonStyle(.bordered)
                Button("Принять") {}.buttonStyle(.bordered)
            }.disabled(true).font(.caption)
        }.padding(.vertical,3)
    }
}

struct RichDemoContactDetails: View {
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            LabeledContent("О себе",value:"Люблю музыку и путешествия")
            LabeledContent("Номер",value:"+0 000 000-00-00")
        }.font(.subheadline)
    }
}

struct RichDemoArchive: View {
    var body: some View {
        List {
            Section {
                Label("Архив чатов",systemImage:"archivebox").proMaxRow()
                Text("Архивирование чатов MAX ещё не подключено.")
                    .font(.footnote).foregroundStyle(.secondary).proMaxRow()
            }
            Section("Тестовая сцена") {
                row("Старые проекты","Группа","Проект завершён","person.2.fill")
                row("Планы на лето","Личный чат","До встречи!","person.fill")
                row("Объявления","Канал","Последний пост","megaphone.fill")
            }
        }.proMaxList().proMaxBars().navigationTitle("Архив чатов")
    }
    private func row(_ title: String,_ type: String,_ message: String,_ symbol: String) -> some View {
        HStack(spacing:12) {
            Image(systemName:symbol).foregroundStyle(Color.primary).frame(width:40,height:40)
                .background(Color.primary.opacity(0.08),in:Circle())
            VStack(alignment:.leading,spacing:4) {
                Text(title).font(.headline)
                Text(type).font(.caption)
                Text(message).font(.subheadline).foregroundStyle(.secondary)
            }
        }.proMaxRow()
    }
}
#endif
