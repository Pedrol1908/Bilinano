// GPL-3.0 · IntroTextLayout, IntroReadingPosition and RelatedReadingPosition.
// The inline and side-panel lists have separate mounts. Their only shared
// state is an anchor tied to this video and login session.
import SwiftUI
import UIKit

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

    final class Passage:UITextView,UITextViewDelegate {
        var publish:((IntroTextLayout) -> Void)?
        var navigate:((URL) -> Void)?
        var content:AttributedString?
        var typeSize:DynamicTypeSize?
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
        guard view.content != text || view.typeSize != typeSize else { return }
        view.content = text
        view.typeSize = typeSize
        let styled = NSMutableAttributedString(attributedString:NSAttributedString(text))
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        styled.addAttributes([.font:UIFont.preferredFont(forTextStyle:.subheadline,compatibleWith:view.traitCollection),
                              .foregroundColor:UIColor.label,.paragraphStyle:paragraph],
                             range:NSRange(location:0,length:styled.length))
        view.attributedText = styled
        view.reset()
    }
    static func dismantleUIView(_ view:Passage,coordinator:()) { view.retire() }
    func sizeThatFits(_ proposal:ProposedViewSize,uiView:Passage,context:Context) -> CGSize? {
        guard let width = proposal.width,width > 0,width.isFinite else { return nil }
        let size = uiView.sizeThatFits(CGSize(width:width,height:.greatestFiniteMagnitude))
        return CGSize(width:width,height:ceil(size.height))
    }
}
