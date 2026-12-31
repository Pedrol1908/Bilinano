// GPL-3.0 · OfflineVideoPlayerScreen.kt / OfflineEpisodePickerSheet
import SwiftUI

struct OfflinePlaylistPanel: View {
    let current: SavedVideo
    let rows: [SavedVideo]
    let select: (SavedVideo) -> Void
    let remove: (SavedVideo) -> Void

    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage("remember") private var remember = true
    @AppStorage("privateMode") private var privateMode = false
    @State private var scope: HistoryScope?
    @State private var result: Snapshot?
    @State private var all = false
    @State private var query = ""
    @State private var pending: Deletion?
    @State private var jump = UUID()
    @FocusState private var searching: Bool

    private typealias Policy = OfflinePlaylistPolicy
    private struct Request: Equatable {
        let scope: HistoryScope
        let revision: UUID
        let playing: Policy.Copy
        let allowed: Set<Policy.Copy>
    }
    private struct Snapshot {
        let request: Request
        let lists: Policy.Lists
    }
    private struct Deletion {
        let request: Request
        let target: SavedVideo
    }
    private struct Entry: Identifiable {
        let index: Int
        let row: SavedVideo
        var id: String { row.id }
    }
    private struct Location: Equatable {
        let all: Bool
        let jump: UUID
    }

    init(current: SavedVideo, rows: [SavedVideo], select: @escaping (SavedVideo) -> Void,
         remove: @escaping (SavedVideo) -> Void) {
        self.current = current
        self.rows = rows
        self.select = select
        self.remove = remove
    }

    // Completed downloads are device-local. Only expose the caller's allowed
    // subset, while the same account and history session are still active.
    private var request: Request? {
        guard let scope, scope.accepts(library.historyScope, loggedIn: library.account?.id),
              library.ready, phase == .active, !library.privacy.locked, !library.showLogin,
              library.stored.contains(where: { Policy.matches(current, $0) }) else { return nil }
        let allowed = Set(rows.filter { CacheJob.valid($0.item) }.map(Policy.Copy.init))
        guard allowed.contains(Policy.Copy(current)) else { return nil }
        return Request(scope: scope, revision: library.storedRevision,
                       playing: Policy.Copy(current), allowed: allowed)
    }

    var body: some View {
        let ticket = request
        Group {
            if scope == nil {
                ProgressView()
            } else if let ticket {
                if let result, result.request == ticket {
                    if result.lists.group.isEmpty {
                        ContentUnavailableView("当前缓存不可播放", systemImage: "film.stack")
                    } else {
                        playlist(result)
                    }
                } else {
                    ProgressView("读取缓存…")
                }
            } else {
                ContentUnavailableView("当前缓存列表不可用", systemImage: "lock")
            }
        }
        .onAppear { if scope == nil { scope = library.historyScope } }
        .onChange(of: Policy.Copy(current)) {
            query = ""
            all = false
            pending = nil
        }
        .task(id: ticket) {
            pending = nil
            result = nil
            guard let ticket else { return }
            let lists = await Self.scan(current: current, stored: library.stored, allowed: ticket.allowed)
            guard !Task.isCancelled, request == ticket else { return }
            if !lists.hasTabs { all = false }
            let active = lists.displaysAll(all) ? lists.all : lists.group
            if !Policy.searchable(active) { query = "" }
            result = Snapshot(request: ticket, lists: lists)
        }
        .alert("删除此缓存？", isPresented: Binding(get: { pending != nil }, set: {
            if !$0 { pending = nil }
        }), presenting: pending) { deletion in
            Button("取消", role: .cancel) { pending = nil }
            Button("删除", role: .destructive) {
                pending = nil
                if let target = live(deletion.target, request: deletion.request) { remove(target) }
            }
        } message: { deletion in
            Text("将从本机移除「\(deletion.target.item.title)」及其缓存文件。")
        }
    }

    private nonisolated static func scan(current: SavedVideo, stored: [SavedVideo],
                                         allowed: Set<Policy.Copy>) async -> Policy.Lists {
        let permitted = stored.filter { allowed.contains(Policy.Copy($0)) }
        return Policy.build(current: current, rows: permitted) { copy in
            !Task.isCancelled && copy.playableFiles && CacheTransfer.completeLegacyTracks(copy)
        }
    }

    private func live(_ target: SavedVideo, request ticket: Request) -> SavedVideo? {
        guard target.id != current.id, request == ticket, result?.request == ticket,
              ticket.allowed.contains(Policy.Copy(target)),
              result?.lists.all.contains(where: { Policy.matches(target, $0) }) == true else { return nil }
        return library.stored.first { Policy.matches(target, $0) }
    }

    private func playlist(_ snapshot: Snapshot) -> some View {
        let lists = snapshot.lists
        let showingAll = lists.displaysAll(all)
        let active = showingAll ? lists.all : lists.group
        let index = active.firstIndex { $0.id == current.id } ?? 0
        let entries = Policy.visibleIndices(active, query: query).map { Entry(index: $0, row: active[$0]) }
        let title = showingAll ? "全部缓存" : DownloadList.multiPartTitle([DownloadListRow(stored: current)])
        return VStack(spacing: 12) {
            HStack {
                Text(title.isEmpty ? "当前列表" : title).font(.headline).lineLimit(2)
                Spacer()
                Text("\(index + 1)/\(active.count)").monospacedDigit().foregroundStyle(.secondary)
                Button {
                    searching = false
                    query = ""
                    jump = UUID()
                } label: {
                    Label("定位当前播放", systemImage: "scope").labelStyle(.iconOnly)
                }
            }
            .padding(.horizontal)
            if lists.hasTabs {
                Picker("缓存列表", selection: $all) {
                    Text("当前列表 (\(lists.group.count))").tag(false)
                    Text("全部缓存 (\(lists.all.count))").tag(true)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .onChange(of: all) { query = ""; searching = false }
            }
            if Policy.searchable(active) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索标题、拼音或 BV 号", text: $query)
                        .focused($searching).autocorrectionDisabled().textInputAutocapitalization(.never)
                    if !query.isEmpty {
                        Button("清空搜索", systemImage: "xmark.circle.fill") { query = "" }
                            .labelStyle(.iconOnly).foregroundStyle(.secondary)
                    }
                }
                .padding(10)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal)
            }
            ScrollViewReader { proxy in
                List(entries) { entry in
                    line(entry, collection: showingAll || current.item.episode > 0, ticket: snapshot.request)
                        .id(entry.id)
                }
                .listStyle(.plain)
                .scrollDismissesKeyboard(.immediately)
                .overlay {
                    if entries.isEmpty { ContentUnavailableView.search(text: query) }
                }
                .task(id: Location(all: showingAll, jump: jump)) {
                    guard query.trimmed.isEmpty else { return }
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    proxy.scrollTo(active[max(0, index - 2)].id, anchor: .top)
                }
            }
        }
        .padding(.top, 8)
    }

    private func line(_ entry: Entry, collection: Bool, ticket: Request) -> some View {
        let copy = entry.row
        let playing = entry.id == current.id
        let row = DownloadListRow(stored: copy)
        let title = Policy.title(row, index: entry.index, collection: collection)
        let details = metadata(copy, row: row, playing: playing)
        return HStack(spacing: 12) {
            Button {
                if let target = live(copy, request: ticket) { select(target) }
            } label: {
                HStack {
                    if playing {
                        Image(systemName: "waveform").foregroundStyle(Color.accentColor)
                            .accessibilityLabel("当前播放")
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).fontWeight(playing ? .semibold : .regular)
                            .foregroundStyle(playing ? Color.accentColor : Color.primary)
                            .multilineTextAlignment(.leading).lineLimit(2)
                        if !details.isEmpty {
                            Text(details).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(playing)
            if !playing {
                Button(role: .destructive) {
                    if let target = live(copy, request: ticket) {
                        pending = Deletion(request: ticket, target: target)
                    }
                } label: {
                    Image(systemName: "trash").frame(width: 44, height: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("删除缓存 \(title)")
            }
        }
    }

    private func metadata(_ copy: SavedVideo, row: DownloadListRow, playing: Bool) -> String {
        var parts: [String] = []
        if !row.qualityDesc.isEmpty { parts.append(row.qualityDesc) }
        if row.duration > 0 { parts.append(Format.clock(row.duration)) }
        if copy.resources?.availableCaptions.isEmpty == false { parts.append("字幕") }
        if copy.resources?.segments.isEmpty == false { parts.append("弹幕") }
        if !playing && remember && !privateMode {
            // Never inherit the downloading account's server position.
            var item = copy.item
            item.progress = 0
            item.viewedAt = 0
            let second = library.savedPosition(item)
            if second > 1 { parts.append("上次看到 " + Format.clock(second)) }
        }
        return parts.joined(separator: " · ")
    }
}
