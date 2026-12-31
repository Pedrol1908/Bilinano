// GPL-3.0 · DanmakuComposerPolicy, DanmakuSendDialog, VideoPlaybackViewModel,
// DanmakuRepository, ApiClient and SendDanmakuResponse.
import Foundation

enum DanmakuComposerPolicy {
    enum Control { case capsule,compact,menu }
    static func control(width:Double,space:Double) -> Control {
        guard width.isFinite,width > 0,space.isFinite else { return .menu }
        if width >= 720,space >= 96 { return .capsule }
        if width < 480,space >= 44 { return .compact }
        return .menu
    }
    static func accepts(_ text:String) -> Bool { text.utf16.count <= 100 }

    struct Draft:Equatable,Sendable {
        var text = ""
        var color = 0xFFFFFF
        var size = 25
        var mode = 1
        var attention = false
        var ready:Bool { !text.trimmed.isEmpty && DanmakuComposerPolicy.accepts(text) }
        // resolveEffectiveDanmakuSendColor. Keep a restored draft intact
        // during the membership lookup but never submit its sentinel as RGB.
        func effective(vip:Bool) -> Self {
            guard !vip,color == DanmakuColorPolicy.gradientOption else { return self }
            var next = self
            next.color = 0xFFFFFF
            return next
        }
        var sentInPager:Self {
            var next = self
            next.text = ""
            next.attention = false
            return next
        }
    }
    struct Visit:Identifiable,Equatable,Sendable {
        let id = UUID()
        let source:BulletWindow.Source
        var portrait = false
    }
    struct Saved:Equatable,Sendable {
        let source:BulletWindow.Source
        let draft:Draft
        func restore(for next:BulletWindow.Source) -> Draft { source == next ? draft : Draft() }
    }
    // DanmakuSettingsStore persists only these three numeric preferences.
    // Neither the text nor the creator command belongs in UserDefaults.
    struct SendStyle:Equatable,Sendable {
        let color,mode,size:Int
        init(color:Int,mode:Int,size:Int) {
            self.color = (0...0xFFFFFF).contains(color) || color == DanmakuColorPolicy.gradientOption ? color : 0xFFFFFF
            self.mode = [1,4,5].contains(mode) ? mode : 1
            self.size = [18,25].contains(size) ? size : 25
        }
        init(_ draft:Draft) { self.init(color:draft.color,mode:draft.mode,size:draft.size) }
        static func read(_ defaults:UserDefaults = .standard) -> Self {
            .init(color:defaults.object(forKey:"danmaku_send_color") as? Int ?? 0xFFFFFF,
                  mode:defaults.object(forKey:"danmaku_send_mode") as? Int ?? 1,
                  size:defaults.object(forKey:"danmaku_send_font_size") as? Int ?? 25)
        }
        func save(_ defaults:UserDefaults = .standard) {
            let previous = Self.read(defaults)
            if previous.color != color { defaults.set(color,forKey:"danmaku_send_color") }
            if previous.mode != mode { defaults.set(mode,forKey:"danmaku_send_mode") }
            if previous.size != size { defaults.set(size,forKey:"danmaku_send_font_size") }
        }
        func restore(_ saved:Saved?,for source:BulletWindow.Source) -> Draft {
            var result = saved?.restore(for:source) ?? Draft()
            result.color = color
            result.mode = mode
            result.size = size
            return result
        }
    }

    // Keep playback ownership above the keyboard, style picker and color
    // sheet. Only the matching editor can finish a send or return its pause.
    struct LandscapeSession {
        private(set) var visit:Visit?
        private(set) var saved:Saved?
        private(set) var initial:Draft?
        private var style:SendStyle?
        var pause = NativePause()
        mutating func open(_ editor:Visit,style:SendStyle) -> Bool {
            guard visit == nil,!editor.portrait,!editor.source.offline,editor.source.aid > 0,editor.source.cid > 0,
                  let scope = editor.source.scope,scope.primary > 0 else { return false }
            if saved?.source != editor.source { saved = nil }
            visit = editor
            self.style = style
            initial = style.restore(saved,for:editor.source)
            pause = NativePause()
            return true
        }
        mutating func change(_ draft:Draft,for editor:Visit) -> SendStyle? {
            guard editor == visit,DanmakuComposerPolicy.accepts(draft.text) else { return nil }
            saved = .init(source:editor.source,draft:draft)
            let next = SendStyle(draft)
            guard next != style else { return nil }
            style = next
            return next
        }
        mutating func close(_ editor:Visit,delivered:Bool) -> NativePause? {
            guard editor == visit else { return nil }
            let owned = pause
            invalidate(keeping:delivered ? nil : editor.source)
            return owned
        }
        mutating func invalidate(keeping source:BulletWindow.Source? = nil) {
            if source == nil || saved?.source != source { saved = nil }
            visit = nil
            initial = nil
            style = nil
            pause.discard()
        }
    }
    // PortraitVideoPager remembers styles and unsent input per BV and CID.
    // A revisit may restore that text, but never the previous editor or its
    // in-flight request. Only the committed page owns a send.
    struct PortraitSession<Page:Equatable> {
        private struct Key:Hashable {
            let bv:String
            let aid,cid:Int
        }
        private struct Active {
            let editor:Visit
            let page:Page
            let key:Key
        }
        private var scope:HistoryScope?
        private var entries:[Key:Draft] = [:]
        private var active:Active?
        private static func key(_ source:BulletWindow.Source,bv:String) -> Key? {
            guard !source.offline,!source.key.isEmpty,!bv.trimmed.isEmpty,source.aid > 0,source.cid > 0,
                  let scope = source.scope,scope.primary > 0 else { return nil }
            return .init(bv:bv,aid:source.aid,cid:source.cid)
        }
        func hasText(_ source:BulletWindow.Source,bv:String) -> Bool {
            guard scope == source.scope,let key = Self.key(source,bv:bv) else { return false }
            return entries[key]?.text.trimmed.isEmpty == false
        }
        mutating func open(_ editor:Visit,bv:String,page:Page) -> Draft? {
            guard editor.portrait,let key = Self.key(editor.source,bv:bv) else { return nil }
            if scope != editor.source.scope { self = Self(); scope = editor.source.scope }
            guard active == nil else { return nil }
            active = .init(editor:editor,page:page,key:key)
            return entries[key] ?? Draft()
        }
        func owns(_ editor:Visit,page:Page?) -> Bool {
            guard let active else { return false }
            return editor == active.editor && page == active.page && editor.source.scope == scope
        }
        @discardableResult mutating func change(_ draft:Draft,for editor:Visit,page:Page?) -> Bool {
            guard owns(editor,page:page),let active,DanmakuComposerPolicy.accepts(draft.text) else { return false }
            let style = SendStyle(draft)
            let normalized = style.restore(.init(source:editor.source,draft:draft),for:editor.source)
            entries[active.key] = normalized == Draft() ? nil : normalized
            return true
        }
        @discardableResult mutating func delivered(_ editor:Visit,page:Page?) -> Bool {
            guard owns(editor,page:page),let active else { return false }
            if let draft = entries[active.key] {
                let next = draft.sentInPager
                entries[active.key] = next == Draft() ? nil : next
            }
            self.active = nil
            return true
        }
        mutating func cancel(_ editor:Visit) {
            if active?.editor == editor { active = nil }
        }
        mutating func leavePage() { active = nil }
    }
    // showDanmakuSendDialog pauses only a player that was actually playing.
    // A subsequent play/pause, replacement player, route or seek takes priority
    // over hideDanmakuSendDialog. A +1 request is not a composer visit.
    struct NativePause {
        typealias Identity = PlaybackLifetimePolicy.Identity
        private var appeared = false
        private var request:UUID?
        private var outputs:[String] = []
        private var command:InlinePauseOwner?
        private var lifetime = PlaybackLifetimePolicy()
        mutating func begin(_ composer:Visit,identity:Identity?,outputs:[String],playing:Bool,
                            requested:Bool,position:Double,duration:Double,portrait:Bool = false) -> Bool {
            guard !appeared else { return false }
            appeared = true
            let source = composer.source
            guard playing,requested,composer.portrait == portrait,!source.offline,source.cid > 0,source.aid > 0,
                  let identity,identity.scope.primary > 0,identity.scope == source.scope,
                  identity.media == source.key,identity.player == source.session,!outputs.isEmpty else { return false }
            lifetime.suspend(identity,seconds:position,duration:duration)
            guard lifetime.pending else { return false }
            request = composer.id
            self.outputs = outputs
            return true
        }
        mutating func paused(_ owner:InlinePauseOwner?) {
            guard lifetime.pending,command == nil else { return }
            command = owner
        }
        mutating func discard() {
            lifetime.discard()
            command = nil
            request = nil
            outputs = []
        }
        mutating func finish(_ composer:Visit,identity:Identity?,command:InlinePauseOwner?,outputs:[String],
                             position:Double,duration:Double,stopped:Bool,now:Date = .now) -> Bool {
            defer { discard() }
            guard request == composer.id,let command,self.command == command,command.key == composer.source.key,
                  self.outputs == outputs else { return false }
            return lifetime.take(identity,now:now,position:position,duration:duration,stopped:stopped,allowed:true)
        }
    }
    static func author(user:Int,creator:Int,verified:Bool,ordinaryVideo:Bool,repeatText:Bool) -> Bool {
        verified && ordinaryVideo && !repeatText && user > 0 && creator == user
    }
    struct Submission:Equatable,Sendable {
        let fields:[String:String]
        let paint:DanmakuColorPolicy.Post?
        var attention:Bool { paint == nil }
        init?(_ draft:Draft,aid:Int,cid:Int,progress:Int,vip:Bool,author:Bool) {
            guard aid > 0,cid > 0,(0...Int(Int32.max)).contains(progress),draft.ready else { return nil }
            var args = ["aid":String(aid),"progress":String(progress),"plat":"1"]
            if draft.attention {
                guard author else { return nil }
                paint = nil
                args["type"] = "5"
                args["cid"] = String(cid)
                // sendAttentionCommandDanmaku defaults. The protocol has no 'msg'.
                args["data"] = #"{"duration":6000,"posX":240,"posY":160}"#
            } else {
                guard [1,4,5].contains(draft.mode),[18,25].contains(draft.size),
                      let color = DanmakuColorPolicy.Post(draft.color,vip:vip) else { return nil }
                paint = color
                args["type"] = "1"
                args["oid"] = String(cid)
                args["msg"] = draft.text.trimmed
                args["fontsize"] = String(draft.size)
                args["mode"] = String(draft.mode)
                args["pool"] = "0"
                for (key,value) in color.fields { args[key] = value }
            }
            fields = args
        }
    }
    static func receivedCommand(_ reply:Wire,user:Int,cid:Int) -> Bool {
        // Service.decode returns the root on null data. A root code alone
        // cannot acknowledge a command. Reject a mismatched server target.
        guard reply.valueMap != nil,!reply["code"].exists,user > 0,cid > 0 else { return false }
        if reply["mid"].exists,reply["mid"].actionCount.intValue != user { return false }
        if reply["oid"].exists,reply["oid"].actionCount.intValue != cid { return false }
        return ["command","idStr","id","progress","type","extra","content"].contains { reply[$0].exists }
    }
}
