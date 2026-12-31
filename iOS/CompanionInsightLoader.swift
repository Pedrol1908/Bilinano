// SPDX-License-Identifier: GPL-3.0-or-later
// BiliPai CompanionInsightLoader.kt. Read public samples on demand through
// the same scoped services as the current video. No model traffic or saved
// results. OnDemandRequestCache shares only the currently running work.
import Foundation

enum CompanionInsightLoader {
    typealias Policy = CompanionInsightPolicy
    typealias Sample = Policy.Sample
    typealias Authorization = @MainActor @Sendable () -> Bool
    typealias Progress = @MainActor @Sendable (Policy.Batch) -> Void
    struct Request:Identifiable,Sendable {
        let id = UUID()
        let visit:VideoSummaryPolicy.Visit
        let kind:Policy.Kind
        let durationMS:Int
        let anchorMS:Int?
        let spoilerSafe,privacy:Bool
        let filters:Policy.Filters
        let unified:ContentFilterPolicy
        let bulletSource:BulletWindow.Source?
        var resuming = false
        var key:Policy.ReadKey {
            .init(scope:visit.scope,bv:visit.item.bv,cid:visit.item.cid,aid:visit.item.aid,author:visit.item.mid,
                  kind:kind,durationMS:durationMS,anchorMS:anchorMS,privacy:privacy,spoilerSafe:spoilerSafe,
                  rules:filters.rules,words:filters.words,bulletSession:bulletSource?.session,contentFilter:filters.unified)
        }
        var source:Policy.Source {
            .init(request:id,visit:visit,kind:kind,anchorMS:anchorMS,privacy:privacy,spoilerSafe:spoilerSafe,filters:filters)
        }
        var sharingKey:Policy.ReadKey {
            var value = key
            if resuming { value.continuation = id }
            return value
        }
        func continuation() -> Self {
            Self(visit:visit,kind:kind,durationMS:durationMS,anchorMS:anchorMS,
                 spoilerSafe:spoilerSafe,privacy:privacy,filters:filters,unified:unified,
                 bulletSource:bulletSource,resuming:true)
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
            guard filters.kind == kind,filters.current(in:defaults) else { throw CancellationError() }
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
            let progress:Progress
            let reply:CheckedContinuation<Sample,Error>
        }
        private var pending = Policy.InFlight<Reader>()
        private var jobs:[UUID:Task<Void,Never>] = [:]
        private var latest:[UUID:Policy.Batch] = [:]

        private func leave(_ key:Policy.ReadKey,id:UUID) {
            guard let removed = pending.leave(key,id:id) else { return }
            if let last = removed.stop {
                latest[last] = nil
                jobs.removeValue(forKey:last)?.cancel()
            }
            removed.reader.reply.resume(throwing:CancellationError())
        }
        func revoke(_ request:Request) {
            let key = request.sharingKey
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
        private func publish(_ value:Policy.Batch,key:Policy.ReadKey,generation:UUID) {
            guard prune(key,generation:generation) else { return }
            latest[generation] = value
            for reader in pending.readers(key).values where reader.authorized() { reader.progress(value) }
        }
        private func finish(_ key:Policy.ReadKey,generation:UUID,result:Result<Sample,Error>) {
            jobs[generation] = nil
            latest[generation] = nil
            let waiting = pending.finish(key,generation:generation)
            for reader in waiting {
                if reader.authorized() { reader.reply.resume(with:result) }
                else { reader.reply.resume(throwing:CancellationError()) }
            }
        }
        func get(_ request:Request,batch:Policy.Batch,progress:@escaping Progress,
                 authorized:@escaping Authorization) async throws -> Sample {
            try Task.checkCancellation()
            let key = request.sharingKey
            let id = UUID()
            return try await withTaskCancellationHandler(operation:{
                try await withCheckedThrowingContinuation { (reply:CheckedContinuation<Sample,Error>) in
                    guard !Task.isCancelled,authorized() else {
                        reply.resume(throwing:CancellationError())
                        return
                    }
                    if let owner = pending.generation(key) { prune(key,generation:owner) }
                    let reader = Reader(selection:request.id,authorized:authorized,progress:progress,reply:reply)
                    let (generation,starts) = pending.join(key,id:id,reader:reader)
                    guard starts else {
                        if let value = latest[generation],authorized() { progress(value) }
                        return
                    }
                    jobs[generation] = Task { @MainActor [self] in
                        let result:Result<Sample,Error>
                        do {
                            let sample = try await CompanionInsightLoader.fetch(request,batch:batch,progress:{ [self] value in
                                self.publish(value,key:key,generation:generation)
                            }) { [self] in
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
    static func load(_ request:Request,continuing:Policy.Batch? = nil,progress:@escaping Progress = { _ in },
                     authorized:@escaping Authorization) async throws -> Sample {
        try await request.check(authorized)
        let batch:Policy.Batch
        if request.resuming {
            guard let next = continuing?.continuing(request.key) else { throw CancellationError() }
            batch = next
        } else { batch = Policy.Batch(request.key) }
        var sample:Sample
        do {
            sample = try await SharedReads.shared.get(request,batch:batch,progress:progress,authorized:authorized)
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
    private static func fetch(_ request:Request,batch:Policy.Batch,progress:@escaping Progress,
                              authorized:@escaping Authorization) async throws -> Sample {
        try await request.check(authorized)
        var sample = request.empty
        do {
            let result = try await read(request,batch:batch,progress:progress,authorized:authorized)
            sample = result.sample()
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

    // A refusal or a cancellation invalidates the whole sample. A recoverable
    // failure only marks that page/segment missing; it contributes no bytes.
    private static func page(_ request:Request,recent:Bool,authorized:@escaping Authorization) async throws -> Policy.Portion {
        try await request.check(authorized)
        let visit = request.visit
        let aid = visit.item.aid
        do {
            let batch = try await Service.shared.commentPage(Subject(id:String(aid),type:1),
                root:nil,sort:recent ? 0 : 1,cursor:[:],scope:visit.scope,followGoods:false,locations:false)
            try await request.check(authorized)
            if batch.header?.disabled == true { throw Failure("评论区已关闭",12002) }
            guard !recent || batch.replyIDs != nil else { return .failed(.unavailable) }
            let rows = batch.items.compactMap { row -> CommentContent? in
                if recent,batch.replyIDs?.contains(row.id) != true { return nil }
                return row.content
            }
            let excerpts = Policy.excerpts(rows,aid:aid,rules:.read(request.filters.rules),
                                            creator:visit.item.mid,viewer:visit.scope.primary,unified:request.unified)
            try await request.check(authorized)
            return .comments(empty:rows.isEmpty,lines:excerpts)
        } catch {
            try await request.check(authorized)
            guard !(error is CancellationError),(error as? URLError)?.code != .cancelled,
                  Policy.commentRestriction(error) == nil else { throw error }
            return .failed(.classify(error))
        }
    }
    private static func segment(_ request:Request,number:Int,end:Int,
                                authorized:@escaping Authorization) async throws -> Policy.Portion {
        try await request.check(authorized)
        let start = (number-1)*Policy.segmentMS
        let stop = min(start+Policy.segmentMS,end)
        var parsing = false
        do {
            let raw = try await Service.shared.segmentPayload(cid:request.visit.item.cid,number:number,
                scope:request.visit.scope,requireWeights:false)
            try await request.check(authorized)
            parsing = true
            let bullets = try Danmaku.parseOnline(raw.bytes)
            var counts = [Int:Int](),lines = [String]()
            let memes = request.kind == .memes
            let filter = BulletFilter(String(decoding:request.filters.words,as:UTF8.self),
                                      top:false,bottom:false,scroll:false,color:false)
            let lower = memes ? max(start,end-30_000) : start
            for row in bullets {
                try Task.checkCancellation()
                guard (1...6).contains(row.mode),!row.special,!row.rawText.trimmed.isEmpty,
                      let ms = Int(exactly:(row.start*1000).rounded()),ms >= lower,ms < start+Policy.segmentMS else { continue }
                if memes {
                    guard ms <= end,let text = Policy.memeExcerpt(row,local:filter,unified:request.unified) else { continue }
                    lines.append(text)
                } else if ms < stop { counts[ms/1000,default:0] += 1 }
            }
            try await request.check(authorized)
            return .segment(coveredMS:max(0,stop-start),counts:counts,lines:lines)
        } catch {
            try await request.check(authorized)
            if Danmaku.stopRequests(error) { throw error }
            return .failed(.classify(error,parsing:parsing))
        }
    }
    private static func read(_ request:Request,batch:Policy.Batch,progress:@escaping Progress,
                             authorized:@escaping Authorization) async throws -> Policy.Batch {
        let pending = batch.outstanding
        let end = batch.end
        let readOne:@Sendable (Int) async throws -> Policy.Portion = { number in
            if request.kind.needsDanmaku {
                return try await segment(request,number:number,end:end,authorized:authorized)
            }
            return try await page(request,recent:number == 2,authorized:authorized)
        }
        return try await withThrowingTaskGroup(of:(Int,Policy.Portion).self) { group in
            var output = batch
            var next = min(4,pending.count)
            for number in pending.prefix(next) {
                group.addTask { (number,try await readOne(number)) }
            }
            while let (number,value) = try await group.next() {
                try await request.check(authorized)
                output.record(value,number:number)
                await progress(output)
                if next < pending.count {
                    try await request.check(authorized)
                    let number = pending[next]
                    group.addTask { (number,try await readOne(number)) }
                    next += 1
                }
            }
            return output
        }
    }
}
