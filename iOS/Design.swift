// GPL-3.0 · design-tokens, HomeFeedGridPolicy, VideoCard and VideoCardHistoryProgressPolicy.
import SwiftUI

extension Color {
    init(pai value: Int) {
        self.init(.sRGB, red: Double(value >> 16 & 255)/255, green: Double(value >> 8 & 255)/255,
                  blue: Double(value & 255)/255)
    }
    init(paiHex value: String) {
        let text = value.hasPrefix("#") ? String(value.dropFirst()) : value
        self.init(pai: Int(text, radix: 16) ?? 0)
    }
    static func sakura(_ key:String) -> Color {
        let light = PaiRules.skin(dark:false,key:key) ?? Pai.BiliPink
        let dark = PaiRules.skin(dark:true,key:key) ?? Pai.BiliPink
        return Color(uiColor:UIColor { env in UIColor(Color(pai:env.userInterfaceStyle == .dark ? dark : light)) })
    }
    static let canvas = Color(uiColor: UIColor { env in
        env.userInterfaceStyle == .dark ? UIColor(Color(pai: Pai.DarkBackground)) : UIColor(Color(pai: Pai.BiliBackground))
    })
    static let paper = Color(uiColor: UIColor { env in
        env.userInterfaceStyle == .dark ? UIColor(Color(pai: Pai.DarkSurface)) : .white
    })
}

extension View {
    @ViewBuilder func frosted(_ shape: some Shape) -> some View {
        modifier(PaiMaterial(shape: shape))
    }
    func destinations() -> some View {
        navigationDestination(for: Media.self) { item in
            switch item.kind {
            case .user, .season: CatalogPage(parent: item)
            case .live, .video: Detail(item:item)
            }
        }
    }
    func problem(_ text: Binding<String?>) -> some View {
        alert("BiliPai", isPresented: Binding(get: { text.wrappedValue != nil }, set: { if !$0 { text.wrappedValue = nil } })) {
            Button("好") { text.wrappedValue = nil }
        } message: { Text(text.wrappedValue ?? "") }
    }
}
private struct PaiMaterial<S: Shape>: ViewModifier {
    let shape: S
    @AppStorage("glass") var glass = true
    func body(content: Content) -> some View {
        if glass { content.glassEffect(.regular, in: shape) }
        else { content.background(Color.paper, in: shape) }
    }
}

struct Cover: View {
    let path: String
    var symbol = "play.rectangle.fill"
    init(_ path: String, symbol: String = "play.rectangle.fill") { self.path = path; self.symbol = symbol }
    var body: some View {
        Rectangle().fill(.quaternary)
            .overlay {
                AsyncImage(url: path.secureURL, transaction: .init(animation: .easeOut(duration: 0.15))) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() }
                    else { Image(systemName: symbol).font(.title2).foregroundStyle(.tertiary) }
                }
            }.clipped().accessibilityHidden(true)
    }
}

struct Empty: View {
    let title: String
    var symbol = "play.rectangle"
    var retry: (() -> Void)?
    init(_ title: String, _ symbol: String = "play.rectangle", retry: (() -> Void)? = nil) {
        self.title = title; self.symbol = symbol; self.retry = retry
    }
    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol).font(.headline)
        } actions: {
            if let retry { Button("重新加载", action: retry).buttonStyle(.bordered) }
        }.frame(maxWidth: .infinity).padding(.vertical, 40)
    }
}

enum HomeNotInterested {
    static func values(_ raw:String) -> Set<String> {
        Set(raw.split(separator: ",").map { String($0).trimmed }.filter { !$0.isEmpty })
    }
    static func mids(_ raw:String) -> Set<Int> {
        Set(raw.split(separator: ",").compactMap { Int(String($0).trimmed) }.filter { $0 > 0 })
    }
    static func add(_ value:String,to raw:String) -> String {
        var set = values(raw)
        let trimmed = value.trimmed
        guard !trimmed.isEmpty else { return raw }
        set.insert(trimmed)
        return set.sorted().joined(separator:",")
    }
    static func add(mid:Int,to raw:String) -> String {
        guard mid > 0 else { return raw }
        var set = mids(raw)
        set.insert(mid)
        return set.sorted().map(String.init).joined(separator:",")
    }
    static func add(keywords:Set<String>,to raw:String) -> String {
        var set = values(raw)
        for keyword in keywords {
            let trimmed = keyword.trimmed
            if !trimmed.isEmpty { set.insert(trimmed) }
        }
        return set.sorted().joined(separator:",")
    }
    // Keep the same short-token shape as the upstream keyword extractor.
    private static let stopWords:Set<String> = ["视频","合集","最新","一个","我们","你们","今天","真的","这个"]
    static func extractKeywords(_ title:String) -> Set<String> {
        let normalized = title.lowercased()
        var result = Set<String>()
        if let regex = try? NSRegularExpression(pattern:"[\u4e00-\u9fa5]{2,6}") {
            let range = NSRange(normalized.startIndex...,in:normalized)
            for match in regex.matches(in:normalized,range:range) {
                guard let slice = Range(match.range,in:normalized) else { continue }
                let token = String(normalized[slice])
                if !stopWords.contains(token) { result.insert(token) }
            }
        }
        if let regex = try? NSRegularExpression(pattern:"[a-z0-9]{3,}") {
            let range = NSRange(normalized.startIndex...,in:normalized)
            for match in regex.matches(in:normalized,range:range) {
                guard let slice = Range(match.range,in:normalized) else { continue }
                result.insert(String(normalized[slice]))
            }
        }
        return result
    }
    static func filter(_ items:[Media],bvids:Set<String>,mids:Set<Int> = [],keywords:Set<String> = []) -> [Media] {
        guard !bvids.isEmpty || !mids.isEmpty || !keywords.isEmpty else { return items }
        return items.filter { item in
            if !item.bv.isEmpty,bvids.contains(item.bv) { return false }
            if mids.contains(item.mid) { return false }
            let partition = item.pluginFields?["tname"] ?? ""
            for keyword in keywords where !keyword.isEmpty {
                if item.title.localizedCaseInsensitiveContains(keyword) ||
                    partition.localizedCaseInsensitiveContains(keyword) { return false }
            }
            return true
        }
    }
}

struct VideoMenu: View {
    @Environment(Library.self) private var library
    @AppStorage("homeHiddenBvids") private var hiddenBvids = ""
    @AppStorage("homeHiddenMids") private var hiddenMids = ""
    @AppStorage("homeHiddenKeywords") private var hiddenKeywords = ""
    let item: Media
    private var titleKeywords:Set<String> { HomeNotInterested.extractKeywords(item.title) }
    var body: some View {
        if item.kind == .video {
            if item.episode == 0 {
                let queued = library.later.contains { $0.id == item.id }
                Button { Task { await library.setLater(item, add: !queued) } } label: {
                    Label(queued ? "移出稍后再看" : "稍后再看", systemImage: queued ? "clock.badge.checkmark" : "clock")
                }.disabled(library.changing.contains(item.id))
            }
            Button { library.enqueue(item) } label: { Label("加入听视频", systemImage: "headphones") }
            Menu("首页不感兴趣") {
                Button("这个视频") { hiddenBvids = HomeNotInterested.add(item.bv,to:hiddenBvids) }
                if item.mid > 0 { Button("这个 UP 主") { hiddenMids = HomeNotInterested.add(mid:item.mid,to:hiddenMids) } }
                if let partition = item.pluginFields?["tname"],!partition.isEmpty {
                    Button("分区：" + partition) { hiddenKeywords = HomeNotInterested.add(partition,to:hiddenKeywords) }
                }
                if !titleKeywords.isEmpty {
                    Button("这类标题") { hiddenKeywords = HomeNotInterested.add(keywords:titleKeywords,to:hiddenKeywords) }
                }
            }
        }
        if let url = item.link { ShareLink(item: url) { Label("分享", systemImage: "square.and.arrow.up") } }
    }
}

struct VideoCard: View {
    let item: Media
    var aspect: CGFloat? = nil
    @AppStorage("coverRatio") private var ratioID = CardRatio.standard.rawValue
    var compact = false
    var later = false
    var playlist:[Media] = []
    @Environment(Library.self) private var library
    private var thumb: some View {
        // VideoProgressDisplayPolicy: cloud history wins, -1 means finished.
        let display = later
            ? ProgressDisplayPolicy.watchLater(progress: item.progress, duration: item.duration, viewed: item.progress < 0)
            : ProgressDisplayPolicy.resolve(server: item.progress, duration: item.duration,
                                            localMs: library.savedPosition(item) * 1000, viewedAt: item.viewedAt)
        let fraction = display.fraction
        let ratio = CardRatio(rawValue:ratioID) ?? .standard
        let isVideo = item.kind == .video && aspect == nil
        return Group {
            if isVideo { CardPoster(sources:ratio.sources(item),fit:ratio == .wide) }
            else { Cover(item.cover) }
        }
            .aspectRatio(aspect ?? (isVideo ? ratio.ratio : 1.6),contentMode:.fit)
            .overlay {
                LinearGradient(colors: [.clear, .black.opacity(0.72)], startPoint: UnitPoint(x: 0.5, y: 0.62), endPoint: .bottom)
            }
            .overlay(alignment: .bottom) {
                HStack(spacing: 6) {
                    if item.views > 0 && !compact {
                        Label(Format.count(item.views), systemImage: item.kind == .live ? "person.2.fill" : "play.circle")
                            .labelStyle(.titleAndIcon)
                    }
                    if item.danmaku > 0 && !compact {
                        Label(Format.count(item.danmaku), systemImage: "text.bubble")
                    }
                    Spacer(minLength: 0)
                    if item.kind == .live { Text("直播中") }
                    else if item.duration > 0 { Text(Format.clock(item.duration)).monospacedDigit() }
                }
                .foregroundStyle(.white).font(.system(size: 10, weight: .semibold))
                .minimumScaleFactor(0.72).lineLimit(1).padding(7)
            }
            .overlay(alignment: .bottomLeading) {
                if display.showBar {
                    GeometryReader { size in
                        Rectangle().fill(.tint).frame(width: size.size.width * fraction, height: 3)
                    }.frame(height: 3)
                }
            }
            .overlay(alignment: .topLeading) {
                if item.portrait {
                    Text("竖屏").font(.caption2.bold()).foregroundStyle(.white).padding(4)
                        .background(.black.opacity(0.5), in: .rect(cornerRadius: 4)).padding(6)
                }
            }
    }
    private var metadata: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(item.title).font(.subheadline.weight(.medium))
                .lineLimit(2, reservesSpace: !compact).multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(item.name.or(item.kind == .season ? "" : item.details)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            HStack(spacing: 4) {
                if compact && item.views > 0 { Text("\(Format.count(item.views)) 播放") }
                if item.date > 0 { Text("发布于 " + Format.age(item.date)) }
                if item.kind == .season { Text(item.details) }
                Spacer(minLength: 2)
            }.font(.caption2).foregroundStyle(.secondary).lineLimit(1).padding(.trailing, 18)
        }
    }
    var body: some View {
        Group {
            if playlist.isEmpty { NavigationLink(value:item) { cardLabel } }
            else { NavigationLink { Detail(item:item,playlist:playlist,watchLater:later) } label: { cardLabel } }
        }
        .buttonStyle(.plain)
        .contextMenu { VideoMenu(item: item) }
        .overlay(alignment: .bottomTrailing) {
            Menu { VideoMenu(item: item) } label: {
                Image(systemName: "ellipsis").rotationEffect(.degrees(90)).font(.caption.weight(.bold))
                    .foregroundStyle(.secondary).frame(width: 34,height: 34).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("更多操作")
        }
    }
    private var cardLabel: some View {
            Group {
                if compact {
                    HStack(spacing: 10) {
                        thumb.frame(width: 140).clipShape(.rect(cornerRadius: 9))
                        metadata
                    }.padding(9)
                } else {
                    VStack(spacing: 0) {
                        thumb
                        metadata.padding(9)
                    }
                }
            }.background(Color.paper).clipShape(.rect(cornerRadius: 12)).contentShape(Rectangle())
    }
}
