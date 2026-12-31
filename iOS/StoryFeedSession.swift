// GPL-3.0 · StoryFeedSession.kt and StoryContinuationStore.
import Foundation
import Observation

@MainActor @Observable final class StoryFeedSession {
    private(set) var rows:[Media] = []
    private(set) var busy = false
    private(set) var exhausted = false
    private(set) var message:String?
    private(set) var sourceLabel = "短视频"

    private static var store = StoryFeedPolicy.Store()
    @ObservationIgnored private var scope:HistoryScope?
    @ObservationIgnored private var queue = StoryFeedPolicy.Queue()
    @ObservationIgnored private var seed:Media?
    @ObservationIgnored private var fixture:[Media]?
    @ObservationIgnored private var lease:UUID?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var loading:Task<StoryFeedPolicy.Page,Error>?
    @ObservationIgnored private var discovery = PortraitRecommendationPolicy.Cursor()
    @ObservationIgnored private var appending:Task<PortraitRecommendationPolicy.Result,Error>?

    func start(scope:HistoryScope,seed:Media? = nil,onlyVertical:Bool = false,minRatio:Double = 1,
               fixture:[Media]? = nil) {
        let minimum = onlyVertical ? StoryFeedPolicy.ratio(minRatio) : nil
        guard self.scope != scope || self.seed?.key != seed?.key ||
                queue.minimum != minimum || self.fixture != fixture else { return }
        stop(scope:scope)
        self.scope = scope
        self.seed = seed
        self.fixture = fixture
        queue = StoryFeedPolicy.Queue(minimum:minimum)
        if let fixture {
            rows = fixture
            exhausted = true
            return
        }
        if let seed {
            queue.append([StoryFeedPolicy.Entry(media:seed)])
        } else if !UserDefaults.standard.bool(forKey:"privateMode") {
            let claim = Self.store.claim(scope:scope,minimum:minimum,now:ProcessInfo.processInfo.systemUptime)
            lease = claim.0
            queue = claim.1
        }
        rows = queue.items.map(\.media)
        sourceLabel = queue.cursor.source == .home ? "首页推荐" : "短视频"
    }

    func stop(scope:HistoryScope) {
        generation = UUID()
        loading?.cancel()
        loading = nil
        appending?.cancel()
        appending = nil
        discovery = .init()
        if self.scope == scope,let lease,!UserDefaults.standard.bool(forKey:"privateMode") {
            Self.store.save(queue,lease:lease,now:ProcessInfo.processInfo.systemUptime)
        }
        self.scope = nil
        lease = nil
        queue = StoryFeedPolicy.Queue()
        seed = nil
        fixture = nil
        rows = []
        busy = false
        exhausted = false
        message = nil
    }

    func visit(_ id:String) { queue.visit(id) }

    func retain(scope:HistoryScope,videos:Set<String>,mode:PortraitRecommendationPolicy.Mode,
                vertical:Bool,ratio:Double,privacyChanged:Bool) {
        guard self.scope == scope,fixture == nil else { return }
        generation = UUID()
        loading?.cancel()
        loading = nil
        appending?.cancel()
        appending = nil
        if privacyChanged || mode != .automatic { lease = nil }
        queue.retain(videos,minimum:vertical ? StoryFeedPolicy.ratio(ratio) : nil,home:mode == .home)
        rows = queue.items.map(\.media)
        discovery.initial = true
        busy = false
        message = nil
        exhausted = false
        sourceLabel = mode.rawValue
    }

    func next(scope:HistoryScope,current:Media?,existing:[Media],mode:PortraitRecommendationPolicy.Mode,
              detail:Bool,blocked:Set<String>,personal:Bool) async {
        guard self.scope == scope,fixture == nil,!busy,!Task.isCancelled else { return }
        let session = generation
        busy = true
        queue.cursor.begin()
        exhausted = false
        message = nil
        defer {
            if session == generation { busy = false; loading = nil; appending = nil }
        }
        if let current,!current.bv.isEmpty,detail || mode != .automatic {
            let cursor = discovery
            let first = seed ?? existing.first ?? current
            let minimum = queue.minimum
            let seen = queue.seen
            let job = Task {
                try await Service.shared.portraitBatch(cursor,mode:mode,first:first,current:current,
                    existing:existing,seen:seen,blocked:blocked,scope:scope,minimum:minimum,personal:personal)
            }
            appending = job
            do {
                let response = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
                guard session == generation,!Task.isCancelled else { return }
                discovery = response.next
                switch response.source {
                case .story:sourceLabel = "短视频"
                case .home,.discover:sourceLabel = "首页推荐"
                case .related:sourceLabel = "相关推荐"
                case .later:sourceLabel = "稍后再看"
                case nil:break
                }
                if queue.append(response.entries) { rows = queue.items.map(\.media) }
                else {
                    exhausted = true
                    message = "暂时没有新视频，可重试或切换推荐来源"
                }
            } catch {
                guard session == generation,!Task.isCancelled else { return }
                message = error is CancellationError ? "账号状态已变化，请重新加载" : error.localizedDescription
            }
            return
        }
        while !Task.isCancelled && session == generation {
            let cursor = queue.cursor, minimum = queue.minimum, origin = seed?.bv ?? "", seen = queue.seen
            let job = Task {
                try await Service.shared.storyPage(cursor,scope:scope,seed:origin,minimum:minimum,seen:seen)
            }
            loading = job
            do {
                let page = try await withTaskCancellationHandler {
                    try await job.value
                } onCancel: { job.cancel() }
                guard session == generation,!Task.isCancelled else { return }
                let appended = queue.append(page.entries)
                sourceLabel = cursor.source == .home ? "首页推荐" : "短视频"
                switch queue.cursor.received(rawEmpty:page.rawEmpty,appended:appended,onlyVertical:minimum != nil) {
                case .ready:
                    rows = queue.items.map(\.media)
                    return
                case .fetch: continue
                case .exhausted:
                    exhausted = true
                    message = "暂时没有新的推荐视频，请重试"
                    return
                }
            } catch {
                guard session == generation,!Task.isCancelled else { return }
                if error is CancellationError {
                    message = "账号状态已变化，请重新加载"
                    return
                }
                // Never turn account, entitlement or verification refusals into a new request.
                if cursor.source == .story && error is StoryFeedPolicy.StoryUnavailable {
                    queue.cursor.fallback()
                    continue
                }
                message = error.localizedDescription
                return
            }
        }
    }
}
