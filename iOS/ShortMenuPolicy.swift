// GPL-3.0 · PortraitVideoPager.onNotInterested and TodayWatchFeedbackStore.
import Foundation

// A portrait rejection is a local recommendation preference for one BV.
// It carries no creator/keyword signal and is unrelated to a public dislike.
struct ShortMenuPolicy:Codable,Equatable,Sendable {
    // A resize may drop the visible-page callback for a frame. Bind the
    // window to the committed media, not the temporary viewport geometry.
    struct Landscape:Equatable,Sendable {
        let scope:HistoryScope
        let visit,loan:UUID?
        let generation:UInt
        let slot,key:String
        let cid:Int
        static func rotateLocally(expanded:Bool,waiting:Bool,width:Double,height:Double) -> Bool {
            expanded && !waiting && width.isFinite && height.isFinite && width > 0 && height > width
        }
    }
    static func milliseconds(_ seconds:Double) -> Int? {
        guard seconds.isFinite else { return nil }
        return Int(exactly:(max(0,seconds) * 1000).rounded(.down))
    }
    struct Recent:Codable,Equatable,Sendable {
        let bvid,title,creatorName:String
        let creatorMid:Int
        let dislikedAtMillis:Int64
    }
    private(set) var dislikedBvids:[String] = []
    private(set) var recentDislikedVideos:[Recent] = []
    static func key(_ scope:HistoryScope) -> String {
        "portrait.feedback.\(scope.primary).\(scope.history)"
    }
    static func read(_ scope:HistoryScope,defaults:UserDefaults = .standard) -> Self {
        guard !defaults.bool(forKey:"privateMode"),let payload = defaults.data(forKey:key(scope)),
              let value = try? JSONDecoder().decode(Self.self,from:payload) else { return Self() }
        return value
    }
    func write(_ expected:HistoryScope,current:HistoryScope,user:Int?,defaults:UserDefaults = .standard) -> Bool {
        guard expected.accepts(current,loggedIn:user),!defaults.bool(forKey:"privateMode"),
              let data = try? JSONEncoder().encode(self) else { return false }
        if dislikedBvids.isEmpty { defaults.removeObject(forKey:Self.key(current)) }
        else { defaults.set(data,forKey:Self.key(current)) }
        return true
    }
    mutating func mark(_ item:Media,at stamp:Date = Date()) {
        let bv = item.bv.trimmed
        guard item.kind == .video,!bv.isEmpty,item.episode == 0,
              let millis = Int64(exactly:(stamp.timeIntervalSince1970 * 1000).rounded(.down)) else { return }
        restore(bv)
        dislikedBvids.append(bv)
        dislikedBvids = Array(dislikedBvids.suffix(200))
        recentDislikedVideos.append(.init(bvid:bv,title:item.title.trimmed,creatorName:item.name.trimmed,
            creatorMid:max(0,item.mid),dislikedAtMillis:millis))
        recentDislikedVideos = Array(recentDislikedVideos.suffix(24))
    }
    mutating func restore(_ bvid:String) {
        let bv = bvid.trimmed
        dislikedBvids.removeAll { $0 == bv }
        recentDislikedVideos.removeAll { $0.bvid == bv }
    }
    // StoryFeedSession returns cumulative rows. Changing the filter must
    // never shift a playing slot, reinsert a page, or drop an explicit seed.
    struct Feed {
        private(set) var received = 0
        private(set) var rows:[Media] = []
        mutating func retain(_ videos:Set<String>,received:Int) {
            rows.removeAll { !videos.contains($0.bv) }
            self.received = received
        }
        @discardableResult mutating func append(_ raw:[Media],feedback:ShortMenuPolicy,seed:String?) -> Bool {
            guard raw.count > received else { return false }
            let before = rows.count
            let hidden = Set(feedback.dislikedBvids)
            for index in received..<raw.count {
                let item = raw[index]
                if (index == 0 && item.key == seed) || !hidden.contains(item.bv.trimmed) { rows.append(item) }
            }
            received = raw.count
            return before != rows.count
        }
    }
}
