// GPL-3.0 · SponsorFeedBadge, VideoCard, RelatedVideoItem and PlayerUpNextAndDrawerOverlays.
import SwiftUI
import Combine

@MainActor @Observable
private final class SponsorBadgeSettings {
    static let shared = SponsorBadgeSettings()
    private(set) var config = SponsorBlock.config()
    private(set) var localRevision = 0
    private(set) var remoteRevision = 0
    @ObservationIgnored private var token:AnyCancellable?

    private init() {
        let center = NotificationCenter.default
        token = center.publisher(for:.sponsorChanged)
            .merge(with:center.publisher(for:.sponsorLocalBadgesChanged),
                   center.publisher(for:.sponsorRemoteBadgesChanged))
            .map { $0.name }
            .sink { [weak self] name in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    switch name {
                    case .sponsorLocalBadgesChanged: self.localRevision &+= 1
                    case .sponsorRemoteBadgesChanged: self.remoteRevision &+= 1
                    default: self.config = SponsorBlock.config()
                    }
                }
            }
    }
}

struct SponsorFeedBadge:View {
    let bvid:String
    var offline = false
    var inScroll = true
    var alignment:Alignment = .topLeading
    @Environment(\.scenePhase) private var phase
    @State private var visible = false
    @State private var marked:SponsorFeedGate?

    var body:some View {
        let settings = SponsorBadgeSettings.shared
        let gate = SponsorFeedGate(bvid,config:settings.config,offline:offline,
                                   remoteRevision:settings.remoteRevision,localRevision:settings.localRevision)
        let active = phase == .active && (visible || !inScroll) ? gate : nil
        Color.clear
            .overlay(alignment:alignment) {
                if let gate,marked == gate {
                    Text("恰饭").font(.caption2.bold()).foregroundStyle(.white)
                        .padding(.horizontal,5).padding(.vertical,3)
                        .background(.black.opacity(0.72),in:.rect(cornerRadius:5))
                        .padding(4).accessibilityLabel("含赞助片段")
                        .accessibilityIdentifier("sponsor-badge-\(gate.bvid)")
                }
            }
            .allowsHitTesting(false)
            .onChange(of:gate) {
                if gate == nil { marked = nil }
            }
            .onScrollVisibilityChange(threshold:0.05) { visible = $0 }
            .task(id:active) {
                guard let active else { return }
                await refresh(active)
            }
    }

    private func refresh(_ gate:SponsorFeedGate) async {
        let loader = SponsorSegmentLoader.shared
        let remote = !gate.server.isEmpty
        var failures = 0
        if remote {
            let cached = await loader.peek(gate.bvid,server:gate.server,backups:gate.backups)
            if cached == nil { try? await Task.sleep(for:.milliseconds(180)) }
        }
        while !Task.isCancelled {
            var badge:SponsorSegmentLoader.Badge?
            var failed = false
            if remote {
                do { badge = try await loader.badge(gate.bvid,server:gate.server,backups:gate.backups) }
                catch { failed = true }
            }
            guard !Task.isCancelled else { return }
            var present = badge?.present
            if present != true,gate.local {
                do { present = try await SponsorStore.shared.hasSponsor(gate.bvid) }
                catch { failed = true; present = nil }
            }
            guard !Task.isCancelled else { return }
            // A failed remote-only refresh must not erase the previous label.
            if let present { marked = present ? gate : nil }
            let delay:TimeInterval
            if failed {
                failures = min(5,failures + 1)
                delay = SponsorFeedGate.retrySeconds(failures)
            } else if let badge,badge.expires > 0 {
                failures = 0
                delay = max(0.1,badge.expires - Date().timeIntervalSince1970)
            } else { return }
            do { try await Task.sleep(for:.seconds(delay)) } catch { return }
        }
    }
}
