// GPL-3.0 · VideoTagFilter / VideoCatalogRepository. Only the ordinary video
// detail page uses this auxiliary pool. No HOME, story or external fallback.
import SwiftUI

@MainActor private final class RelatedRequests<Value:Sendable> {
    private struct Entry {
        let task:Task<Value,Error>
        var readers:Set<UUID>
    }
    private var pending:[RelatedLookupKey:Entry] = [:]

    private func leave(_ key:RelatedLookupKey,_ id:UUID) {
        guard var entry = pending[key],entry.readers.remove(id) != nil else { return }
        if entry.readers.isEmpty {
            pending[key] = nil
            entry.task.cancel()
        } else { pending[key] = entry }
    }

    func get(_ key:RelatedLookupKey,load:@escaping @MainActor () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        let id = UUID()
        let task:Task<Value,Error>
        if var entry = pending[key] {
            entry.readers.insert(id)
            pending[key] = entry
            task = entry.task
        } else {
            guard pending.count < RelatedTagPolicy.pendingLimit else { throw CancellationError() }
            task = Task { try await load() }
            pending[key] = Entry(task:task,readers:[id])
        }
        defer { leave(key,id) }
        return try await withTaskCancellationHandler {
            let result = try await task.value
            try Task.checkCancellation()
            return result
        } onCancel: {
            Task { @MainActor in self.leave(key,id) }
        }
    }
}

@MainActor final class RelatedVideoLookup {
    static let shared = RelatedVideoLookup()
    private var pages = RelatedMemory<[Media]>(limit:32,ttl:45)
    private let requests = RelatedRequests<[Media]>()
    private let tagRequests = RelatedRequests<Void>()
    private var tags = RelatedTagPolicy()
    private var slots = RelatedTagSlots<CheckedContinuation<Bool,Never>>()
    private var nextStart:TimeInterval = 0
    private var now:TimeInterval { ProcessInfo.processInfo.systemUptime }

    private static func fetch(_ key:RelatedLookupKey) async throws -> [Media] {
        try await withThrowingTaskGroup(of:[Media].self) { group in
            group.addTask { try await Service.shared.related(key.bv,scope:key.scope) }
            group.addTask {
                try await Task.sleep(for:.seconds(8))
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            guard let rows = try await group.next() else { throw CancellationError() }
            return rows
        }
    }

    func invalidate(_ bv:String,scope:HistoryScope) {
        pages.remove(RelatedLookupKey(scope:scope,bv:bv))
    }

    func page(_ bv:String,scope:HistoryScope) async throws -> [Media] {
        try Task.checkCancellation()
        let key = RelatedLookupKey(scope:scope,bv:bv)
        if let cached = pages.get(key,now:now) { return cached }
        return try await requests.get(key) { [self] in
            let rows:[Media]
            do { rows = try await Self.fetch(key) }
            catch {
                try Task.checkCancellation()
                guard RelatedTagPolicy.retry(error) else { throw error }
                try await Task.sleep(for:.milliseconds(500))
                rows = try await Self.fetch(key)
            }
            try Task.checkCancellation()
            pages.set(rows,for:key,now:now)
            return rows
        }
    }

    func project(_ rows:[Media],scope:HistoryScope,words:[String],prefetch:Bool,
                 unified:ContentFilterPolicy = .disabled) -> RelatedTagPolicy.Projection {
        tags.project(rows,scope:scope,words:words,now:now,prefetch:prefetch,unified:unified)
    }

    private func lookup(_ key:RelatedLookupKey) async throws {
        try Task.checkCancellation()
        let id = UUID()
        let started = await withTaskCancellationHandler {
            await withCheckedContinuation { (ticket:CheckedContinuation<Bool,Never>) in
                guard !Task.isCancelled else { ticket.resume(returning:false); return }
                switch slots.enter(id,ticket) {
                case .started: ticket.resume(returning:true)
                case .queued: break
                case .rejected: ticket.resume(returning:false)
                }
            }
        } onCancel: {
            Task { @MainActor in self.slots.cancelWaiting(id)?.resume(returning:false) }
        }
        guard started else { throw CancellationError() }
        defer { slots.leave(id)?.resume(returning:true) }
        try Task.checkCancellation()
        while nextStart > now {
            try await Task.sleep(for:.seconds(max(0,nextStart - now)))
        }
        try Task.checkCancellation()
        // Another lookup may have completed or opened the circuit while we waited.
        guard tags.mayRequest(key,now:now) else { throw CancellationError() }
        nextStart = now + RelatedTagPolicy.interval
        do {
            let data = try await Service.shared.scopedRequest(key.zone ? .getVideoInfo : .getVideoTags,
                                                              ["bvid":key.bv],scope:key.scope)
            try Task.checkCancellation()
            let names = try key.zone ? RelatedTagPolicy.zones(data,bv:key.bv) : RelatedTagPolicy.tags(data)
            tags.loaded(names,for:key,now:now)
        } catch {
            if !Task.isCancelled,!(error is CancellationError),(error as? URLError)?.code != .cancelled {
                tags.failed(key,code:(error as? Failure)?.code ?? 0,now:now)
            }
            throw error
        }
    }

    func prefetch(_ keys:[RelatedLookupKey],updated:@MainActor () -> Void) async {
        guard !keys.isEmpty,!Task.isCancelled else { return }
        await withTaskGroup(of:Bool.self) { group in
            for key in keys.prefix(RelatedTagPolicy.pendingLimit) {
                group.addTask { [self] in
                    do {
                        try await self.tagRequests.get(key) { [self] in try await self.lookup(key) }
                        return !Task.isCancelled
                    } catch { return false }
                }
            }
            for await changed in group {
                guard !Task.isCancelled else { group.cancelAll(); return }
                if changed { updated() }
            }
        }
    }
}

struct RelatedTagButton:View {
    @Binding var words:String
    @State private var editing = false
    @State private var draft = ""
    var body:some View {
        Button {
            draft = words
            editing = true
        } label: {
            Image(systemName:words.isEmpty ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                .frame(width:36,height:36)
        }
        .accessibilityLabel("相关推荐标签过滤")
        .accessibilityIdentifier("related-tag-filter")
        .sheet(isPresented:$editing) {
            NavigationStack {
                Form {
                    Section {
                        TextEditor(text:$draft)
                            .frame(minHeight:130)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .accessibilityLabel("屏蔽标签关键词")
                        if !draft.isEmpty { Button("清空关键词",role:.destructive) { draft = "" } }
                    } header: {
                        Text("屏蔽包含这些关键词的视频标签")
                    } footer: {
                        Text("每行一个关键词，不区分大小写。仅用于普通视频的相关推荐。保存后会向哔哩哔哩查询标签，查询失败时保留视频。清空只关闭本页的独立规则。插件中的统一内容过滤可单独设置。")
                    }
                    NavigationLink("内容过滤与规则备份") { ContentFilterSettings() }
                }
                .navigationTitle("推荐标签过滤")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) { Button("取消") { editing = false } }
                    ToolbarItem(placement:.confirmationAction) {
                        Button("保存") {
                            words = RelatedTagPolicy.keywords(draft).joined(separator:"\n")
                            editing = false
                        }
                    }
                }
            }
        }
    }
}
