// GPL-3.0 · StoryFeedSession.kt and StoryContinuationStore.
import Foundation
import Observation

@MainActor @Observable final class StoryFeedSession {
    private(set) var rows:[Media] = []
    private(set) var busy = false
    private(set) var exhausted = false
    private(set) var message:String?

    private static var store = StoryFeedPolicy.Store()
    @ObservationIgnored private var scope:HistoryScope?
    @ObservationIgnored private var queue = StoryFeedPolicy.Queue()
    @ObservationIgnored private var seed:Media?
    @ObservationIgnored private var fixture:[Media]?
    @ObservationIgnored private var lease:UUID?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var loading:Task<StoryFeedPolicy.Page,Error>?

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
    }

    func stop(scope:HistoryScope) {
        generation = UUID()
        loading?.cancel()
        loading = nil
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

    func next(scope:HistoryScope) async {
        guard self.scope == scope,fixture == nil,!busy,!Task.isCancelled else { return }
        let session = generation
        busy = true
        queue.cursor.begin()
        exhausted = false
        message = nil
        defer {
            if session == generation { busy = false; loading = nil }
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
