// SPDX-License-Identifier: GPL-3.0-or-later
// BiliPai CompanionInsightLoader.kt. Read public samples on demand through
// the same scoped services as the current video. No model traffic or saved
// results. OnDemandRequestCache shares only the currently running work.
import Foundation

enum CompanionInsightLoader {
    typealias Policy = CompanionInsightPolicy
    typealias Sample = Policy.Sample
    typealias Authorization = @MainActor @Sendable () -> Bool
    struct Request:Identifiable,Sendable {
        let id = UUID()
        let visit:VideoSummaryPolicy.Visit
        let kind:Policy.Kind
        let durationMS:Int
        let anchorMS:Int?
        let spoilerSafe,privacy:Bool
        let rules:Data
        let words:String
        let bulletSource:BulletWindow.Source?
        var key:Policy.ReadKey {
            .init(scope:visit.scope,bv:visit.item.bv,cid:visit.item.cid,aid:visit.item.aid,author:visit.item.mid,
                  kind:kind,durationMS:durationMS,anchorMS:anchorMS,privacy:privacy,spoilerSafe:spoilerSafe,
                  rules:rules,words:Data(words.utf8),bulletSession:bulletSource?.session)
        }
        var source:Policy.Source {
            .init(request:id,visit:visit,kind:kind,anchorMS:anchorMS,privacy:privacy,spoilerSafe:spoilerSafe)
        }
        var empty:Sample { Sample(kind:kind,anchorMS:anchorMS) }

        func check(_ authorized:Authorization) async throws {
            try Task.checkCancellation()
            guard await authorized() else { throw CancellationError() }
            try Task.checkCancellation()
            let defaults = UserDefaults.standard
            guard defaults.bool(forKey:CompanionChatPolicy.enabledKey),
                  defaults.bool(forKey:"privateMode") == privacy,kind.allowed(spoilerSafe:spoilerSafe) else {
                throw CancellationError()
            }
            switch kind {
            case .comments,.compare:
                guard (defaults.data(forKey:LocalCommentRules.storage) ?? Data()) == rules else { throw CancellationError() }
            case .memes:
                guard (defaults.string(forKey:"dmWords") ?? "").utf8.elementsEqual(words.utf8) else { throw CancellationError() }
            case .peaks:break
            }
            if kind.needsDanmaku {
                guard let bulletSource,!bulletSource.offline,bulletSource.scope == visit.scope,
                      bulletSource.key == visit.item.key,bulletSource.aid == visit.item.aid,
                      bulletSource.cid == visit.item.cid else { throw CancellationError() }
            }
        }
    }
    @MainActor private final class SharedReads {
        static let shared = SharedReads()
        private struct Reader {
            let selection:UUID
            let authorized:Authorization
            let reply:CheckedContinuation<Sample,Error>
        }
        private var pending = Policy.InFlight<Reader>()
        private var jobs:[UUID:Task<Void,Never>] = [:]

        private func leave(_ key:Policy.ReadKey,id:UUID) {
            guard let removed = pending.leave(key,id:id) else { return }
            if let last = removed.stop { jobs.removeValue(forKey:last)?.cancel() }
            removed.reader.reply.resume(throwing:CancellationError())
        }
        func revoke(_ request:Request) {
            let key = request.key
            for (id,reader) in pending.readers(key) where reader.selection == request.id {
                leave(key,id:id)
            }
        }
        // The first reader can close before the last segment arrives. Never
        // let its permission stand for the others, in either direction.
        @discardableResult private func prune(_ key:Policy.ReadKey,generation:UUID) -> Bool {
            guard pending.generation(key) == generation else { return false }
            for (id,reader) in pending.readers(key) where !reader.authorized() {
                leave(key,id:id)
            }
            return pending.generation(key) == generation
        }
        private func finish(_ key:Policy.ReadKey,generation:UUID,result:Result<Sample,Error>) {
            jobs[generation] = nil
            let waiting = pending.finish(key,generation:generation)
            for reader in waiting {
                if reader.authorized() { reader.reply.resume(with:result) }
                else { reader.reply.resume(throwing:CancellationError()) }
            }
        }
        func get(_ request:Request,authorized:@escaping Authorization) async throws -> Sample {
            try Task.checkCancellation()
            let key = request.key
            let id = UUID()
            return try await withTaskCancellationHandler(operation:{
                try await withCheckedThrowingContinuation { (reply:CheckedContinuation<Sample,Error>) in
                    guard !Task.isCancelled,authorized() else {
                        reply.resume(throwing:CancellationError())
                        return
                    }
                    if let owner = pending.generation(key) { prune(key,generation:owner) }
                    let reader = Reader(selection:request.id,authorized:authorized,reply:reply)
                    let (generation,starts) = pending.join(key,id:id,reader:reader)
                    guard starts else { return }
                    jobs[generation] = Task { @MainActor [self] in
                        let result:Result<Sample,Error>
                        do {
                            let sample = try await CompanionInsightLoader.fetch(request) { [self] in
                                self.prune(key,generation:generation)
                            }
                            try Task.checkCancellation()
                            result = .success(sample)
                        } catch { result = .failure(error) }
                        finish(key,generation:generation,result:result)
                    }
                }
            },onCancel:{
                Task { @MainActor in self.leave(key,id:id) }
            })
        }
    }
    @MainActor static func revoke(_ request:Request) { SharedReads.shared.revoke(request) }
    static func load(_ request:Request,authorized:@escaping Authorization) async throws -> Sample {
        try await request.check(authorized)
        var sample:Sample
        do {
            sample = try await SharedReads.shared.get(request,authorized:authorized)
        } catch {
            // A late failure must not record a refusal on a replacement CID.
            try await request.check(authorized)
            throw error
        }
        try await request.check(authorized)
        // Bind only after fan-out. Shared work has no right to supply a
        // different reader's request ID, visit, or permission to the model.
        sample.source = request.source
        return sample
    }
    private static func fetch(_ request:Request,authorized:@escaping Authorization) async throws -> Sample {
        try await request.check(authorized)
        var sample = request.empty
        do {
            switch request.kind {
            case .comments,.compare:sample = try await comments(request,authorized:authorized)
            case .memes,.peaks:sample = try await danmaku(request,authorized:authorized)
            }
        } catch {
            try await request.check(authorized)
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            if request.kind == .comments || request.kind == .compare {
                sample.notice = Policy.commentRestriction(error) ?? "评论读取失败，请检查网络后重试。"
            } else {
                // The owning player records a server-side closure or denial
                // for this exact CID. A post-only restriction is not a read ban.
                if let reason = Danmaku.restriction(error),reason != .postingDisabled { throw error }
                sample.notice = Danmaku.restriction(error)?.message ?? "弹幕读取失败，请检查网络后重试。"
            }
        }
        try await request.check(authorized)
        return sample
    }

    private struct Page:Sendable {
        let empty:Bool
        let lines:[String]
    }
    private static func page(_ request:Request,recent:Bool,authorized:@escaping Authorization) async throws -> Page? {
        if recent,request.kind != .compare { return nil }
        try await request.check(authorized)
        let visit = request.visit
        let aid = visit.item.aid
        do {
            let batch = try await Service.shared.commentPage(Subject(id:String(aid),type:1),
                root:nil,sort:recent ? 0 : 1,cursor:[:],scope:visit.scope,followGoods:false,locations:false)
            try await request.check(authorized)
            if batch.header?.disabled == true { throw Failure("评论区已关闭",12002) }
            guard !recent || batch.replyIDs != nil else { return nil }
            let rows = batch.items.compactMap { row -> CommentContent? in
                if recent,batch.replyIDs?.contains(row.id) != true { return nil }
                return row.content
            }
            let excerpts = Policy.excerpts(rows,aid:aid,rules:.read(request.rules),
                                            creator:visit.item.mid,viewer:visit.scope.primary)
            return Page(empty:rows.isEmpty,lines:excerpts)
        } catch {
            try await request.check(authorized)
            guard recent,!(error is CancellationError),(error as? URLError)?.code != .cancelled,
                  Policy.commentRestriction(error) == nil else { throw error }
            return nil
        }
    }
    private static func comments(_ request:Request,authorized:@escaping Authorization) async throws -> Sample {
        var result = request.empty
        guard request.visit.item.aid > 0 else {
            result.notice = "当前视频没有可用的评论区。"
            return result
        }
        async let hot = page(request,recent:false,authorized:authorized)
        async let latest = page(request,recent:true,authorized:authorized)
        guard let first = try await hot else { throw Failure("热评获取失败") }
        let second = try await latest
        if request.kind == .compare {
            result = Policy.comparison(first.lines,recent:second?.lines)
        } else { result.comments = first.lines }
        if !result.ready,result.notice == nil {
            result.notice = first.empty && (second?.empty ?? true) ? "暂时没有可读取的评论。" : "过滤后没有可供总结的文字评论。"
        }
        return result
    }

    private struct Segment:Sendable {
        let number:Int
        let coveredMS:Int
        var counts = [Int:Int]()
        var lines = [String]()
    }
    private static func segment(_ request:Request,number:Int,end:Int,authorized:@escaping Authorization) async throws -> Segment? {
        try await request.check(authorized)
        let start = (number-1)*Policy.segmentMS
        let stop = min(start+Policy.segmentMS,end)
        do {
            let raw = try await Service.shared.segmentPayload(cid:request.visit.item.cid,number:number,
                scope:request.visit.scope,requireWeights:false)
            try await request.check(authorized)
            let bullets = try Danmaku.parseOnline(raw.bytes)
            var result = Segment(number:number,coveredMS:max(0,stop-start))
            let memes = request.kind == .memes
            let filter = BulletFilter(memes ? request.words : "",top:false,bottom:false,scroll:false,color:false)
            let lower = memes ? max(start,end-30_000) : start
            for row in bullets {
                try Task.checkCancellation()
                guard (1...6).contains(row.mode),!row.special,!row.rawText.trimmed.isEmpty,
                      let ms = Int(exactly:(row.start*1000).rounded()),ms >= lower,ms < start+Policy.segmentMS else { continue }
                if memes {
                    guard ms <= end,filter.allows(row),let text = Policy.clean(row.rawText,limit:64) else { continue }
                    result.lines.append(text)
                } else if ms < stop { result.counts[ms/1000,default:0] += 1 }
            }
            return result
        } catch {
            try await request.check(authorized)
            if Danmaku.stopRequests(error) { throw error }
            return nil
        }
    }
    private static func danmaku(_ request:Request,authorized:@escaping Authorization) async throws -> Sample {
        var result = request.empty
        let memes = request.kind == .memes
        let end:Int
        let indices:[Int]
        if memes {
            end = request.anchorMS ?? 0
            indices = Policy.memeIndices(end)
            result.total = indices.count
        } else {
            guard request.durationMS > 0 else {
                result.notice = "尚未获取当前分 P 时长，请在播放就绪后重试。"
                return result
            }
            end = min(request.durationMS,request.anchorMS ?? request.durationMS)
            result.total = end > 0 ? (end-1)/Policy.segmentMS+1 : 0
            indices = Policy.indices(result.total)
        }
        guard end > 0,!indices.isEmpty else {
            result.notice = memes ? "请先播放一段，再解读当前片段的弹幕梗。" : "请先播放一段，再分析已看部分的弹幕。"
            return result
        }
        let segments = try await withThrowingTaskGroup(of:Segment?.self) { group in
            var output = [Segment]()
            var next = min(4,indices.count)
            // Replenish one slot at a time. A closed or denied response
            // terminates all siblings instead of keeping a partial sample.
            for number in indices.prefix(next) {
                group.addTask { try await segment(request,number:number,end:end,authorized:authorized) }
            }
            while let reply = try await group.next() {
                if let reply { output.append(reply) }
                if next < indices.count {
                    try await request.check(authorized)
                    let number = indices[next]
                    group.addTask { try await segment(request,number:number,end:end,authorized:authorized) }
                    next += 1
                }
            }
            return output.sorted { $0.number < $1.number }
        }
        try await request.check(authorized)
        result.loaded = segments.count
        let fetched = Set(segments.map(\.number))
        result.missingSegments = indices.filter { !fetched.contains($0) }
        if segments.isEmpty {
            result.notice = memes ? "未能读取当前片段的弹幕，请重试。" : "弹幕分段读取失败，请稍后重试。"
        } else if memes {
            result.sayings = Policy.sayings(segments.flatMap(\.lines))
            if result.sayings.isEmpty { result.notice = "这段时间没有可用弹幕。可播放到出现弹幕的位置再试。" }
        } else {
            var counts = [Int:Int]()
            var covered = 0
            for segment in segments {
                covered += segment.coveredMS
                counts.merge(segment.counts,uniquingKeysWith:+)
            }
            result.peaks = Policy.peaks(counts,coveredSeconds:(covered+999)/1000)
            if counts.isEmpty { result.notice = "未发现普通弹幕。" }
            else if result.peaks.isEmpty { result.notice = "未发现明显的弹幕高峰。" }
        }
        return result
    }
}
