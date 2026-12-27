// GPL-3.0 · NextWatchSuggestion, NextWatchOverlay, VideoPlaybackViewModel,
// EndScreenNextPromptPolicy and PlayerUpNextAndDrawerOverlays.
import Foundation

struct NextWatchPolicy:Equatable {
    enum Kind:Equatable {
        case part(Int),collection(Int),playlist(Int),queue,related
        var label:String {
            switch self {
            case .part:return "下一 P"
            case .collection:return "合集下一集"
            case .playlist,.queue:return "接下来观看"
            case .related:return "推荐观看"
            }
        }
    }
    struct Target:Equatable {
        let kind:Kind
        let item:Media
    }
    struct Visit:Equatable {
        let token:UUID
        let key:String
        let style:Int
    }
    struct Offer:Equatable {
        let visit:Visit
        let mode:CompletionChoice
        let target:Target
    }
    struct Sample:Equatable {
        let visit:Visit
        let seconds:Int?
        let eligible:Bool
        let offer:Offer?
    }

    // Upper-corner hints are explicit choices. They neither require nor
    // enable autoplay. An adopted external queue owns cross-video ordering.
    static func hint(source:Media,mode:CompletionChoice,parts:[Part],entries:[Media],
                     external:Bool,queued:Media?,related:[Media],reverseParts:Bool = false) -> Target? {
        guard mode != .repeatOne,VideoUpNext.eligible(source),source.cid > 0 else { return nil }
        if let index = parts.firstIndex(where:{ $0.id == source.cid }),
           let destination = VideoPartOrderPolicy.next(index,count:parts.count,forward:true,reversed:reverseParts) {
            let part = parts[destination]
            guard part.id > 0,part.id != source.cid else { return nil }
            var item = source
            item.cid = part.id
            item.title = part.title.isEmpty ? "第 \(destination+1) P" : part.title
            item.cover = part.cover.isEmpty ? source.cover : part.cover
            item.duration = part.duration
            item.progress = 0
            item.viewedAt = 0
            return Target(kind:.part(destination),item:item)
        }
        if external || !entries.isEmpty {
            guard let index = EpisodeGuide.playbackIndex(of:source,in:entries,external:external),
                  let to = PlayerRemoteSession.adjacent(current:index,count:entries.count,
                      next:true,wrap:mode == .loop),VideoUpNext.valid(entries[to],current:source) else { return nil }
            return Target(kind:external ? .playlist(to) : .collection(to),item:entries[to])
        }
        if let queued,VideoUpNext.valid(queued,current:source) { return Target(kind:.queue,item:queued) }
        guard mode != .ordered,mode != .loop,
              let item = related.first(where:{ $0.bv != source.bv && VideoUpNext.valid($0,current:source) })
        else { return nil }
        return Target(kind:.related,item:item)
    }

    private(set) var visit:Visit?
    private(set) var pinned:Offer?
    private(set) var retired = false
    mutating func observe(_ sample:Sample) {
        if sample.visit != visit {
            visit = sample.visit
            retired = false
            pinned = nil
        }
        guard !retired else { return }
        guard sample.seconds != nil else {
            if pinned != nil && sample.visit.style == 1 { retired = true }
            pinned = nil
            return
        }
        // A pause, gesture or a covered player only hides a still-valid card.
        guard sample.eligible else { return }
        if let pinned,pinned != sample.offer {
            retired = true
        } else if let offer = sample.offer,offer.visit == sample.visit {
            pinned = offer
        }
    }
    func visible(_ sample:Sample) -> Offer? {
        guard !retired,sample.eligible,sample.seconds != nil,sample.visit == visit,
              let pinned,sample.offer == pinned else { return nil }
        return pinned
    }
    mutating func close(_ offer:Offer) {
        if offer == pinned { retired = true }
    }
}
