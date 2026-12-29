// GPL-3.0 · IntroTextLayout, IntroReadingPosition and RelatedReadingPosition.
// The inline and side-panel lists have separate mounts. Their only shared
// state is an anchor tied to this video and login session.
import SwiftUI
import UIKit

// Share the same scaled font and baseline distance across TextKit and
// SwiftUI. Keep the natural line height as a floor for accessibility fonts.
struct VideoReadingTypography:DynamicProperty {
    @AppStorage(VideoReadingPolicy.sizeKey) private var size = 0
    @AppStorage(VideoReadingPolicy.spacingKey) private var spacing = 1
    @ScaledMetric(relativeTo:.subheadline) private var base:CGFloat = 15
    @Environment(\.legibilityWeight) private var weight
    func metrics(_ role:VideoReadingPolicy.Role) -> VideoReadingPolicy.Metrics {
        .init(base:base,size:size,spacing:spacing,role:role)
    }
    @MainActor func font(_ metrics:VideoReadingPolicy.Metrics) -> UIFont {
        UIFont.systemFont(ofSize:metrics.points,weight:weight == .bold ? .semibold : .regular)
    }
}

private struct VideoReadingText:ViewModifier {
    let role:VideoReadingPolicy.Role
    var typography = VideoReadingTypography()
    func body(content:Content) -> some View {
        let metrics = typography.metrics(role)
        let font = typography.font(metrics)
        content.font(Font(font)).lineSpacing(metrics.extraLeading(natural:font.lineHeight))
    }
}

extension View {
    @ViewBuilder func videoReadingText(_ role:VideoReadingPolicy.Role = .comment,enabled:Bool = true) -> some View {
        if enabled { modifier(VideoReadingText(role:role)) }
        else { self }
    }
}

struct VideoReadingSettings:View {
    private typealias P = VideoReadingPolicy
    @AppStorage(VideoReadingPolicy.sizeKey) private var size = 0
    @AppStorage(VideoReadingPolicy.spacingKey) private var spacing = 1
    var body:some View {
        Form {
            Section {
                Picker("评论与简介字号",selection:Binding<P.Size>(
                    get:{ P.Size(rawValue:size) ?? .follow },set:{ size = $0.rawValue })) {
                    ForEach(P.Size.allCases,id:\.rawValue) { option in
                        Text(option.label).tag(option)
                    }
                }.accessibilityIdentifier("video-reading-size")
                Picker("正文行距",selection:Binding<P.Spacing>(
                    get:{ P.Spacing(rawValue:spacing) ?? .standard },set:{ spacing = $0.rawValue })) {
                    ForEach(P.Spacing.allCases,id:\.rawValue) { option in
                        Text(option.label).tag(option)
                    }
                }.accessibilityIdentifier("video-reading-spacing")
            } footer: {
                Text("在系统动态字体的基础上调整视频简介、评论正文和楼中楼回复。作者、日期和操作按钮保持原来的大小。")
            }
            Section("简介预览") {
                Text("沿着海岸线走到灯塔，看看潮水退去后露出的礁石。\n今天的旅程从清晨的第一班渡轮开始。")
                    .videoReadingText(.introduction)
            }
            Section("评论预览") {
                VStack(alignment:.leading,spacing:6) {
                    Text("旅行笔记").font(.subheadline.bold()).foregroundStyle(.secondary)
                    Text("02:35 的海浪声很好听。\n下次能介绍一下沿途的步行路线吗？").videoReadingText()
                    Text("刚刚  ·  回复").font(.caption).foregroundStyle(.secondary)
                }
            }
            Button("恢复默认字号和行距") {
                size = P.Size.follow.rawValue
                spacing = P.Spacing.standard.rawValue
            }.disabled(size == P.Size.follow.rawValue && spacing == P.Spacing.standard.rawValue)
        }.navigationTitle("评论与简介").navigationBarTitleDisplayMode(.inline)
    }
}

struct DetailFramesKey:PreferenceKey {
    static let defaultValue = DetailReadingFrames()
    static func reduce(value:inout DetailReadingFrames,nextValue:() -> DetailReadingFrames) {
        value.merge(nextValue())
    }
}

private struct ReadingOwnerKey:EnvironmentKey {
    static let defaultValue:UUID? = nil
}
extension EnvironmentValues {
    var detailReadingOwner:UUID? {
        get { self[ReadingOwnerKey.self] }
        set { self[ReadingOwnerKey.self] = newValue }
    }
}
private struct ReadingFrame:ViewModifier {
    @Environment(\.detailReadingOwner) private var owner
    let make:(CGRect) -> DetailReadingFrames
    func body(content:Content) -> some View {
        content.background {
            if let owner {
                GeometryReader { proxy in
                    Color.clear.preference(key:DetailFramesKey.self,
                        value:make(proxy.frame(in:.named("detail-reading-content"))).assigned(to:owner))
                }.allowsHitTesting(false)
            }
        }
    }
}
extension View {
    func readingFrame(_ make:@escaping (CGRect) -> DetailReadingFrames) -> some View {
        modifier(ReadingFrame(make:make))
    }
}

@MainActor final class DetailReadingSession {
    var position = DetailReadingPosition()
    weak var owner:DetailReadingMount?
    func selectRow(_ key:String,y:Double,current:DetailReadingScope) {
        guard let owner,owner.accepts(current),let frame = owner.frames.rows[key] else { return }
        position.selectRow(key,y:y,frame:frame,current:current)
    }
}

struct DetailReadingHost {
    struct Content:Equatable {
        let scope:DetailReadingScope
        let keys:[String]
        let expanded:Bool
        let ready:Bool
        let failed:Bool
        let size:DynamicTypeSize
    }
    let session:DetailReadingSession
    let content:Content
}

// Share DiscussionPosition's one ScrollPosition. A retired view can still
// publish late geometry, so both its mount and the pane lease must match.
@MainActor final class DetailReadingMount {
    private(set) var frames = DetailReadingFrames()
    private weak var session:DetailReadingSession?
    private weak var motion:InlinePlayerMotion?
    private var lease:UUID?
    private var pending = false
    private var interrupted = false
    private var last:DetailReadingPosition.Move?

    func attach(_ host:DetailReadingHost?,_ lease:UUID?,pane:InlinePlayerPane?) {
        detach()
        guard let host,let lease,let pane,pane.motion.owns(lease) else { return }
        motion = pane.motion
        session = host.session
        host.session.owner = self
        host.session.position.select(host.content.scope)
        self.lease = lease
        interrupted = false
    }
    func accepts(_ current:DetailReadingScope) -> Bool {
        motion?.owns(lease) == true && session?.owner === self && session?.position.scope == current
    }
    func detach() {
        if session?.owner === self { session?.owner = nil }
        session = nil
        motion = nil
        frames = DetailReadingFrames()
        lease = nil
        pending = false
        last = nil
    }
    func touch(_ id:UUID?) {
        guard id == lease else { return }
        pending = false
        interrupted = true
        last = nil
    }
    func remember(_ y:Double,host:DetailReadingHost?,id:UUID?) {
        guard let host,id == lease,accepts(host.content.scope),host.session === session,
              host.content.ready,!host.content.failed else { return }
        host.session.position.record(y,current:host.content.scope,frames:frames,keys:host.content.keys)
    }
    func measure(_ value:DetailReadingFrames,host:DetailReadingHost?,id:UUID?,pane:InlinePlayerPane?,
                 position:Binding<ScrollPosition>) {
        guard let host,let id,value.owner == id,id == lease,accepts(host.content.scope),
              host.session === session,pane?.motion === motion else { return }
        frames = value
        if pending { _ = restore(host,id:id,pane:pane,position:position) }
    }
    @discardableResult func restore(_ host:DetailReadingHost?,id:UUID?,pane:InlinePlayerPane?,
                                     position:Binding<ScrollPosition>) -> Bool {
        guard let host,let pane,let id,id == lease,accepts(host.content.scope),
              host.session === session,pane.motion === motion,!interrupted else { return false }
        let state = host.content
        if !state.expanded { host.session.position.collapse(state.scope) }
        let next = host.session.position.target(state.scope,frames:frames,keys:state.keys,
                                               expanded:state.expanded,ready:state.ready,failed:state.failed)
        guard next != .discard else { pending = false; return false }
        pending = true
        guard last != next else { return true }
        if case .place? = last,case .mount = next { return true }
        last = next
        switch next {
        case .place(let y):
            pane.motion.remember(y,section:0,owner:id)
            position.wrappedValue.scrollTo(y:CGFloat(y+pane.travel))
        case .mount(let key): position.wrappedValue.scrollTo(id:key,anchor:.top)
        case .wait,.discard: break
        }
        return true
    }
}

// Render and measure the same selectable, non-scrolling text view. A second
// guessed layout can choose a different line for mixed Chinese and Latin runs.
struct IntroPassage:UIViewRepresentable {
    let text:AttributedString
    @Binding var measurement:IntroTextLayout?
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize
    var typography = VideoReadingTypography()

    final class Passage:UITextView,UITextViewDelegate {
        var publish:((IntroTextLayout) -> Void)?
        var navigate:((URL) -> Void)?
        var content:AttributedString?
        var typeSize:DynamicTypeSize?
        var readingMetrics:VideoReadingPolicy.Metrics?
        var readingFont:UIFont?
        private var measuredWidth:CGFloat = 0
        private var revision = 0
        func reset() {
            measuredWidth = 0
            revision &+= 1
            setNeedsLayout()
        }
        func retire() {
            revision &+= 1
            delegate = nil
            publish = nil
            navigate = nil
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.width > 0,bounds.width != measuredWidth,textStorage.length > 0 else { return }
            measuredWidth = bounds.width
            let manager = layoutManager
            manager.ensureLayout(for:textContainer)
            var lines:[IntroTextLayout.Line] = []
            let range = manager.glyphRange(for:textContainer)
            manager.enumerateLineFragments(forGlyphRange:range) { rect,_,_,glyphs,_ in
                guard glyphs.length > 0 else { return }
                lines.append(.init(character:manager.characterIndexForGlyph(at:glyphs.location),y:Double(rect.minY)))
            }
            let value = IntroTextLayout(text:textStorage.string,width:Double(measuredWidth),lines:lines)
            revision &+= 1
            let current = revision
            Task { @MainActor [weak self] in
                guard let self,self.revision == current else { return }
                self.publish?(value)
            }
        }
        func textView(_ textView:UITextView,primaryActionFor textItem:UITextItem,defaultAction:UIAction) -> UIAction? {
            guard case .link(let link) = textItem.content else { return defaultAction }
            let opened = content
            return UIAction { [weak self] _ in
                guard let self,self.window != nil,self.content == opened else { return }
                self.navigate?(link)
            }
        }
    }
    func makeUIView(context:Context) -> Passage {
        let view = Passage(usingTextLayoutManager:false)
        view.isEditable = false
        view.isSelectable = true
        view.linkTextAttributes = [.foregroundColor:UIColor.link,
                                   .underlineStyle:NSUnderlineStyle.single.rawValue]
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.delegate = view
        return view
    }
    func updateUIView(_ view:Passage,context:Context) {
        view.publish = { measurement = $0 }
        view.navigate = { openURL($0) }
        let metrics = typography.metrics(.introduction)
        let font = typography.font(metrics)
        guard view.content != text || view.typeSize != typeSize ||
              view.readingMetrics != metrics || view.readingFont != font else { return }
        let selected = view.content == text ? view.selectedRange : nil
        view.content = text
        view.typeSize = typeSize
        view.readingMetrics = metrics
        view.readingFont = font
        let styled = NSMutableAttributedString(attributedString:NSAttributedString(text))
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = metrics.extraLeading(natural:font.lineHeight)
        styled.addAttributes([.font:font,
                              .foregroundColor:UIColor.label,.paragraphStyle:paragraph],
                             range:NSRange(location:0,length:styled.length))
        view.attributedText = styled
        if let selected,selected.location != NSNotFound,selected.length > 0,
           selected.location <= styled.length,selected.length <= styled.length-selected.location {
            view.selectedRange = selected
        }
        view.invalidateIntrinsicContentSize()
        view.reset()
    }
    static func dismantleUIView(_ view:Passage,coordinator:()) { view.retire() }
    func sizeThatFits(_ proposal:ProposedViewSize,uiView:Passage,context:Context) -> CGSize? {
        guard let width = proposal.width,width > 0,width.isFinite else { return nil }
        let size = uiView.sizeThatFits(CGSize(width:width,height:.greatestFiniteMagnitude))
        return CGSize(width:width,height:ceil(size.height))
    }
}
