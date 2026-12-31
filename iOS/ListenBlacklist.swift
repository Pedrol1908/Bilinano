// GPL-3.0 · ListenVideoBlacklistSheet, ListenVideoSectionsDialog,
// AudioModeMusicPlayer and MusicPlayerContent.
import SwiftUI

struct ListenBlacklistMenuAction: View {
    let item: Media
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var privateMode = false

    var body: some View {
        let visit = library.listenVisit
        if !privateMode, !library.temporaryListening, library.canManageListenBlacklist(visit.scope),
           library.listener.audioOnly, let source = library.listener.source,
           source.bv.trimmed != item.bv.trimmed, CacheJob.validBV(item.bv.trimmed), !library.listenBlocked(item) {
            Button("加入听视频黑名单", systemImage: "speaker.slash") {
                guard phase == .active else { return }
                library.blacklistListenEpisode(item.key, source: source.key, visit: visit)
            }
        }
    }
}

struct ListenBlacklistControls: View {
    let visit: ListenQueuePolicy.Visit
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var privateMode = false
    @State private var showing = false

    var body: some View {
        if !privateMode && library.canManageListenBlacklist(visit.scope) {
            Section {
                if visit.editable, let current = library.listener.original,
                   visit.current == current.key, visit.selected != nil,
                   library.listener.audioOnly, library.activeVideo == nil, !library.listeningNearby,
                   CacheJob.validBV(current.bv.trimmed) {
                    Button {
                        guard phase == .active else { return }
                        library.blacklistListenRow(current.key, visit: visit)
                    } label: {
                        Label(library.listenBlocked(current) ? "跳过已屏蔽的当前视频" : "将当前视频加入听视频黑名单",
                              systemImage: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityHint("移除同一视频的所有分 P，继续播放下一首")
                    .accessibilityIdentifier("listen-blacklist-current")
                }
                Button {
                    guard phase == .active, library.canManageListenBlacklist(visit.scope) else { return }
                    showing = true
                } label: {
                    HStack {
                        Label("听视频黑名单", systemImage: "speaker.slash")
                        Spacer()
                        Text("\(library.listenBlacklist.count) 个视频").foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("listen-blacklist-manage")
            }
            .sheet(isPresented: $showing) {
                ListenBlacklistSheet(scope: visit.scope).environment(library)
            }
            .onChange(of: library.historyScope) { showing = false }
            .onChange(of: library.privacy.locked) { if library.privacy.locked { showing = false } }
            .onChange(of: privateMode) { if privateMode { showing = false } }
        }
    }
}

private struct ListenBlacklistSheet: View {
    let scope: HistoryScope
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var privateMode = false
    @State private var clearing: UUID?

    private var allowed: Bool {
        !privateMode && library.canManageListenBlacklist(scope)
    }
    var body: some View {
        let entries = library.listenBlacklist
        let revision = library.listenBlacklistRevision
        NavigationStack {
            Group {
                if !allowed {
                    ContentUnavailableView("黑名单不可用", systemImage: "lock")
                } else if entries.isEmpty {
                    ContentUnavailableView("暂无听视频黑名单", systemImage: "speaker.wave.2",
                        description: Text("屏蔽后，同一视频的所有分 P 将从听视频队列和合集里隐藏。"))
                } else {
                    List {
                        Section {
                            ForEach(entries) { entry in
                                HStack(spacing: 12) {
                                    Cover(CreatorAppearance.image(entry.coverUrl)?.absoluteString ?? "")
                                        .frame(width: 72, height: 48).clipShape(.rect(cornerRadius: 6))
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(entry.title.or(entry.bvid)).font(.subheadline).lineLimit(2)
                                        Text(entry.owner.or(entry.bvid)).font(.caption).foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                    Button("移出") {
                                        guard phase == .active else { return }
                                        library.restoreListenBlacklist(entry, scope: scope, revision: revision)
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("移出黑名单，\(entry.title.or(entry.bvid))")
                                }
                            }
                        } header: {
                            Text("\(entries.count) 个视频")
                        } footer: {
                            Text("仅影响当前账号在本机的听视频功能。移出后可再次加入队列，不会改动收藏夹和稍后再看。")
                        }
                    }
                }
            }
            .navigationTitle("听视频黑名单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                if allowed && !entries.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("清空", role: .destructive) {
                            if phase == .active { clearing = revision }
                        }
                    }
                }
            }
            .confirmationDialog("清空听视频黑名单？", isPresented: Binding(get: { clearing != nil }, set: {
                if !$0 { clearing = nil }
            }), titleVisibility: .visible, presenting: clearing) { snapshot in
                Button("清空", role: .destructive) {
                    guard phase == .active else { return }
                    library.restoreListenBlacklist(nil, scope: scope, revision: snapshot)
                }
                Button("取消", role: .cancel) {}
            } message: { _ in
                Text("将移出全部 \(entries.count) 个视频。")
            }
            .onChange(of: revision) { clearing = nil }
            .onChange(of: phase) { if phase != .active { clearing = nil } }
            .onChange(of: allowed) { if !allowed { dismiss() } }
        }
    }
}
