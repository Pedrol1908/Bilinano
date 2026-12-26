// GPL-3.0 · VideoPlayerSection.rememberVideoHdrPresentationEffect
import AVKit
import Observation

@MainActor @Observable final class PlayerHDRHost {
    private(set) var brightness = 1.0
    @ObservationIgnored private weak var owner:AVPlayerViewController?
    @ObservationIgnored private weak var player:AVPlayer?
    @ObservationIgnored private weak var item:AVPlayerItem?
    @ObservationIgnored private var observer:NSKeyValueObservation?
    @ObservationIgnored private var lookup:Task<Void,Never>?
    @ObservationIgnored private var hdr = false
    @ObservationIgnored private var controls = false
    @ObservationIgnored private var bullets = false
    @ObservationIgnored private var eligible = false
    @ObservationIgnored private var token = UUID()

    func bind(_ owner:AVPlayerViewController,controls:Bool,bullets:Bool,eligible:Bool) {
        let bind = self.owner !== owner || self.player !== owner.player
        guard bind || self.controls != controls || self.bullets != bullets || self.eligible != eligible else { return }
        self.controls = controls
        self.bullets = bullets
        self.eligible = eligible
        if bind {
            observer?.invalidate()
            lookup?.cancel()
            if self.owner !== owner { self.owner?.preferredDisplayDynamicRange = .automatic }
            self.owner = owner
            player = owner.player
            item = nil
            hdr = false
            token = UUID()
            observer = player?.observe(\.currentItem,options:[.new]) { [weak self] player,_ in
                Task { @MainActor [weak self,weak player] in
                    guard let self,let player,self.player === player else { return }
                    self.select()
                }
            }
        }
        Task { @MainActor [weak self] in self?.select() }
    }

    private func select() {
        guard let owner,let player,owner.player === player else { return }
        let next = player.currentItem
        guard item !== next else { apply(); return }
        lookup?.cancel()
        token = UUID()
        let ticket = token
        item = next
        hdr = false
        apply()
        guard let next else { return }
        lookup = Task { @MainActor [weak self,weak next] in
            guard let next else { return }
            do {
                guard let track = try await next.asset.loadTracks(withMediaType:.video).first else { return }
                let formats = try await track.load(.formatDescriptions)
                let detected = formats.contains { format in
                    let value = CMFormatDescriptionGetExtension(format,
                        extensionKey:kCMFormatDescriptionExtension_TransferFunction) as? String
                    return value == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String) ||
                        value == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)
                }
                guard !Task.isCancelled,let self,self.token == ticket,self.item === next,
                      self.player?.currentItem === next else { return }
                self.hdr = detected
                self.apply()
            } catch { /* Unknown transfer functions retain AVKit's automatic presentation. */ }
        }
    }

    private func apply() {
        guard let owner,let player,owner.player === player else { return }
        let active = hdr && eligible && !player.isExternalPlaybackActive && player.currentItem === item
        let state = VideoHDRPolicy(hdr:active,controls:controls,bullets:bullets)
        // AVKit exposes a constrained preset instead of an exact numeric
        // window headroom. Do not change the device's screen brightness.
        let range:AVDisplayDynamicRange = state.constrained ? .constrainedHigh : .automatic
        if owner.preferredDisplayDynamicRange != range { owner.preferredDisplayDynamicRange = range }
        if brightness != state.brightness { brightness = state.brightness }
    }
    func stop() {
        token = UUID()
        observer?.invalidate()
        observer = nil
        lookup?.cancel()
        lookup = nil
        owner?.preferredDisplayDynamicRange = .automatic
        owner = nil
        item = nil
        player = nil
    }
}
