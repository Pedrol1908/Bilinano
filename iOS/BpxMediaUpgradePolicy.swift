// GPL-3.0 · BpxPolicy.samePublisher / inheritedSettings, BpxInstaller,
// BpxExternalMediaStore and BpxMediaNavigation. Local unsigned sources
// retain independent settings, activation and playback namespaces.
import Foundation

enum BpxMediaUpgradePolicy {
    typealias Shelf = ExternalMediaPolicy.Shelf
    enum Origin:String,Codable,Sendable { case file,cookbook,unknown }

    // No signed publisher identity is supplied by the local file picker.
    // A manifest id, version or display name alone cannot inherit settings.
    static func samePackage(_ old:BpxMediaSource,origin:Origin,_ new:BpxMediaSource,from:Origin) -> Bool {
        origin != .unknown && origin == from && old.id == new.id &&
            old.provider == new.provider && old.source.utf8.elementsEqual(new.source.utf8)
    }
    struct Archive:Codable,Equatable,Identifiable,Sendable {
        let sourceID,provider,version:String
        var id:String { provider }
        init(_ source:BpxMediaSource) {
            sourceID = source.id
            provider = source.provider
            version = String(source.version.prefix(80))
        }
        var owner:String { ExternalMediaPolicy.key(provider,"") }
        func matches(_ source:BpxMediaSource) -> Bool {
            source.id == sourceID && source.provider != provider && version.count <= 80 &&
                provider.utf8.count == 68 && provider.hasPrefix("bpx.") &&
                provider.utf8.dropFirst(4).allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
        func counts(in shelf:Shelf,remember:Bool) -> (favorites:Int,history:Int) {
            let group = owner
            return (shelf.favorites.filter { $0.provider == group }.count,
                    remember ? shelf.history.filter { $0.provider == group }.count : 0)
        }
    }
    static func archives(replacing old:BpxMediaSource,with next:BpxMediaSource,
                         earlier:[Archive],shelf:Shelf) -> [Archive] {
        guard old.id == next.id else { return [] }
        // There are at most 200 history and 200 favorite keys in the entire
        // library. Keep the provider only while there is a record to recover.
        let owners = Set(shelf.favorites.map(\.provider)).union(shelf.history.map(\.provider))
        var seen = Set<String>()
        return ([Archive(old)] + earlier).filter { archive in
            archive.matches(next) && owners.contains(archive.owner) && seen.insert(archive.provider).inserted
        }
    }

    // Only the displayed metadata is used to recompute opaque shelf keys.
    // Never load a channel, resolve a route or pass an old key to a script.
    struct Candidate:Equatable,Sendable {
        let item,title:String
        let resume:Bool
        init?(_ entry:ExternalMediaEntry,provider:String,folder:Bool) {
            guard entry.provider == provider,!entry.id.trimmed.isEmpty,!entry.title.trimmed.isEmpty else { return nil }
            item = entry.id
            title = String(entry.title.prefix(256))
            resume = !folder && !entry.live
        }
    }
    static func channel(_ rows:[BpxMediaChannelPolicy.Item],source:BpxMediaSource) -> [Candidate] {
        rows.compactMap { row in
            guard row.videoID == nil,let entry = row.favoriteEntry(source) else { return nil }
            return Candidate(entry,provider:source.provider,folder:!row.detailID.isEmpty)
        }
    }
    static func episodes(_ raw:Wire,groups:[ExternalMediaPolicy.Group],source:BpxMediaSource) -> [Candidate] {
        let locations = BpxMediaChannelPolicy.locations(raw,groups:groups,provider:source.provider)
        return groups.flatMap { group in
            group.episodes.compactMap { entry -> Candidate? in
                guard locations[entry.identity] != nil else { return nil }
                return Candidate(entry,provider:source.provider,folder:false)
            }
        }
    }

    struct Match:Identifiable,Equatable {
        enum Kind:Hashable { case favorite,history }
        struct ID:Hashable {
            let kind:Kind
            let key:String
        }
        let id:ID
        let old:Shelf.Record
        let updated:Shelf.Record
        let title:String
    }
    static func matches(_ candidates:[Candidate],previous:Archive,current:BpxMediaSource,
                        shelf:Shelf,remember:Bool) -> [Match] {
        guard previous.matches(current) else { return [] }
        let owner = previous.owner,newOwner = ExternalMediaPolicy.key(current.provider,"")
        let oldKeys = Set(shelf.favorites.map(\.key)).union(shelf.history.map(\.key))
        let taken = Set(shelf.favorites.map(\.key))
        let inProgress = Set(shelf.history.map(\.key))
        var found = [String:(title:String,key:String,resume:Bool)]()
        var duplicate = Set<String>()
        for row in candidates {
            let prior = ExternalMediaPolicy.key(previous.provider,row.item)
            guard oldKeys.contains(prior) else { continue }
            if found[prior] != nil { duplicate.insert(prior);continue }
            found[prior] = (row.title,ExternalMediaPolicy.key(current.provider,row.item),row.resume)
        }
        func read(_ items:[Shelf.Record],kind:Match.Kind) -> [Match] {
            var seen = Set<String>()
            let collisions = Set(items.compactMap { seen.insert($0.key).inserted ? nil : $0.key })
            return items.compactMap { record -> Match? in
                guard record.provider == owner,let row = found[record.key],!duplicate.contains(record.key),
                      !collisions.contains(record.key) else { return nil }
                switch kind {
                case .favorite:guard !taken.contains(row.key),record.seconds == 0 else { return nil }
                case .history:
                    guard remember,row.resume,!inProgress.contains(row.key),record.seconds >= 5,
                          ExternalMediaPolicy.Handoff.valid(record.seconds) else { return nil }
                }
                return Match(id:.init(kind:kind,key:record.key),old:record,
                             updated:.init(provider:newOwner,key:row.key,seconds:record.seconds),title:row.title)
            }
        }
        return read(shelf.favorites,kind:.favorite) + (remember ? read(shelf.history,kind:.history) : [])
    }
}
