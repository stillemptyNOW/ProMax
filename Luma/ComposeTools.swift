import SwiftUI
import LinkPresentation

enum TextMark:String,CaseIterable {
    case strong = "STRONG", emphasis = "EMPHASIZED", underline = "UNDERLINE", strike = "STRIKETHROUGH", code = "MONOSPACED"
    var title:String {
        switch self {
        case .strong: "Жирный"
        case .emphasis: "Курсив"
        case .underline: "Подчёркнутый"
        case .strike: "Зачёркнутый"
        case .code: "Моноширинный"
        }
    }
    var marker:String {
        switch self {
        case .strong: "**"
        case .emphasis: "__"
        case .underline: "++"
        case .strike: "~~"
        case .code: "\u{60}"
        }
    }
}

struct MessageFormat {
    let text:String
    let spans:[Fields]
    init(_ input:String,enabled:Bool) {
        guard enabled else { text = input; spans = []; return }
        var rest = input[...]
        var result = ""
        var elements:[Fields] = []
        while let start = rest.first {
            if let mark = TextMark.allCases.first(where:{ rest.hasPrefix($0.marker) }),
               let end = rest.dropFirst(mark.marker.count).range(of:mark.marker) {
                let content = rest.dropFirst(mark.marker.count)[..<end.lowerBound]
                if !content.isEmpty {
                    elements.append(["type":mark.rawValue,"from":result.utf16.count,"length":content.utf16.count])
                    result.append(contentsOf:content)
                    rest = rest[end.upperBound...]
                    continue
                }
            }
            result.append(start)
            rest = rest.dropFirst()
        }
        text = result
        spans = elements
    }

    static func render(_ text:String,_ spans:[Fields]) -> AttributedString {
        var value = AttributedString(text)
        let size = text.utf16.count
        for span in spans.prefix(512) {
            guard let name = span["type"] as? String, let mark = TextMark(rawValue:name),
                  let offset = span["from"] as? Int, let count = span["length"] as? Int,
                  offset >= 0, offset < size, count > 0, count <= size-offset,
                  let indices = Range(NSRange(location:offset,length:count),in:text),
                  let range = Range(indices,in:value) else { continue }
            switch mark {
            case .strong: value[range].inlinePresentationIntent = .stronglyEmphasized
            case .emphasis: value[range].inlinePresentationIntent = .emphasized
            case .underline: value[range].underlineStyle = .single
            case .strike: value[range].strikethroughStyle = .single
            case .code: value[range].font = .system(.body,design:.monospaced)
            }
        }
        return value
    }

    private static let links = try? NSDataDetector(types:NSTextCheckingResult.CheckingType.link.rawValue)
    static func link(_ text:String) -> URL? {
        guard let match = links?.firstMatch(in:text,range:NSRange(text.startIndex...,in:text)), let url = match.url,
              ["http","https"].contains(url.scheme?.lowercased() ?? ""), url.user == nil, url.password == nil, url.host != nil else { return nil }
        if url.host?.lowercased() == "max.ru" {
            guard let range = Range(match.range,in:text),
                  NativeMaxLink.matches(text,range:range,address:url.absoluteString) else { return nil }
        }
        return url
    }
}

struct LinkCard:View {
    @Environment(\.reviewMaxLink) private var reviewMaxLink
    @AppStorage(NativeLinkPreview.key) private var linkCards = NativeLinkPreview.defaultValue
    @Environment(\.scenePhase) private var phase
    @State private var failed = false
    let url:URL
    @State private var hidden = false
    @State private var title:String?
    @State private var pending = false
    @State private var provider:LPMetadataProvider?
    var body:some View {
        if !hidden {
            HStack(alignment:.center,spacing:9) {
                Capsule().fill(Color.accentColor.opacity(0.85)).frame(width:2,height:38)
                VStack(alignment:.leading,spacing:3) {
                    if let title { Text(title).font(.subheadline.weight(.semibold)).lineLimit(2) }
                    else if failed { Text("Не удалось загрузить заголовок").font(.caption).foregroundStyle(.secondary) }
                    Text(url.host ?? "").font(title == nil ? .subheadline.weight(.semibold) : .caption)
                        .foregroundStyle(title == nil ? Color.primary : Color.secondary).lineLimit(1)
                    if title == nil && !url.path.isEmpty && url.path != "/" {
                        Text(url.path).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength:2)
                if pending { ProgressView().controlSize(.small) }
                Menu {
                    if let reviewMaxLink, let link = NativeMaxLink(url.absoluteString) {
                        Button("Открыть в ProMax",systemImage:"arrow.right.circle") { reviewMaxLink(link) }
                    } else if title == nil && url.scheme == "https" && !pending &&
                                !["max.ru","www.max.ru"].contains(url.host?.lowercased() ?? "") {
                        Button(failed ? "Повторить запрос к сайту" : "Запросить заголовок у сайта",systemImage:"link") { fetchTitle() }
                    }
                    Button("Скрыть предпросмотр",systemImage:"xmark") { cancelTitle(); hidden = true }
                } label: {
                    Image(systemName:"ellipsis").font(.subheadline.weight(.semibold))
                        .frame(width:44,height:44).contentShape(Rectangle())
                }.accessibilityLabel("Параметры ссылки")
            }
            .padding(.leading,7).padding(.trailing,3).padding(.vertical,2)
            // A subtle reply-style spine instead of a second heavy card.
            .background(Color.primary.opacity(0.045),in:RoundedRectangle(cornerRadius:7))
            .accessibilityElement(children:.contain)
            .accessibilityIdentifier("rich-card-link")
            .onDisappear { cancelTitle() }
            .onChange(of:phase) { _,next in if next != .active { cancelTitle() } }
        }
    }

    private func cancelTitle() {
        provider?.cancel()
        provider = nil
        pending = false
    }

    private var mayRequest: Bool {
        !hidden && NativeLinkPreview.canRequest(url,enabled:linkCards,active:phase == .active,fixture:ScreenshotFixture.active)
    }

    private func fetchTitle() {
        guard mayRequest, title == nil, !pending else { return }
        let loader = LPMetadataProvider()
        provider = loader
        pending = true
        failed = false
        loader.shouldFetchSubresources = false
        loader.timeout = 7
        Task { @MainActor in
            guard provider === loader else { return }
            defer { if provider === loader { cancelTitle() } }
            guard mayRequest, !Task.isCancelled else { return }
            let info = try? await loader.startFetchingMetadata(for:url)
            guard provider === loader, mayRequest, !Task.isCancelled else { return }
            let value = info?.title?.trimmingCharacters(in:.whitespacesAndNewlines)
            if let value, !value.isEmpty { title = value }
            else { failed = true }
        }
    }
}

struct DelayedList:View {
    let chat:Int
    @EnvironmentObject var session:MaxSession
    @Environment(\.dismiss) var dismiss
    @State private var items:[RemoteMessage] = []
    @State private var itemsScope: NativeRemoteDeletionLedger.Scope?
    private var visibleItems: [RemoteMessage] {
        guard let itemsScope else { return [] }
        return session.visibleRemoteMessages(items,in:itemsScope)
    }
    @State private var loading = false
    @State private var failed = false
    var body:some View {
        NavigationStack {
            List {
                if loading { ProgressView() }
                else if failed { Button("Повторить загрузку") { Task { await load() } } }
                else if visibleItems.isEmpty { Text("Нет отложенных сообщений") }
                ForEach(visibleItems) { item in
                    VStack(alignment:.leading) {
                        if let fire = item.fire {
                            Text(Date(timeIntervalSince1970:Double(fire)/1000).formatted()).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(item.text)
                    }
                }
            }.proMaxList().proMaxBars().navigationTitle("Отложенные").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Закрыть") { dismiss() } }
                .task { await load() }.refreshable { await load() }
                .onChange(of:session.remoteDeletionRevision) { _,_ in items = visibleItems }
        }
    }
    private func load() async {
        guard !loading, let scope = session.remoteMessageScope(chat) else { return }
        loading = true
        failed = false
        do {
            let loaded = try await session.delayed(chat)
            if session.remoteMessageScope(chat) == scope {
                itemsScope = scope
                items = session.visibleRemoteMessages(loaded,in:scope)
            } else { items = []; itemsScope = nil }
        }
        catch { items = []; itemsScope = nil; failed = true }
        loading = false
    }
}
