// GPL-3.0 · NearbyPlaybackProgress, NearbyHandoffHost and NearbyRemotePlaybackBanner.
import SwiftUI
import Observation
import UIKit

@MainActor @Observable final class NearbyPreferenceHint {
    static let shared = NearbyPreferenceHint()
    private init() {}

    fileprivate enum Target:Hashable {
        case video(Int),live(Int),sound(Int),language(String),danmaku(Bool)
    }
    fileprivate struct Choice:Identifiable,Equatable {
        let id:Target
        let title:String
    }
    fileprivate struct Card:Equatable,Identifiable {
        let id:UUID
        let headline,detail:String
        let choices:[Choice]
    }
    private struct Visit {
        let id = UUID()
        let binding:NearbyPlayback.Binding
        let video:NearbyPolicy.Video
        let pin,name:String
        let expires:TimeInterval
    }
    @ObservationIgnored private weak var library:Library?
    @ObservationIgnored private weak var transport:Transport?
    @ObservationIgnored private var visit:Visit?
    @ObservationIgnored private var timer:Task<Void,Never>?
    fileprivate private(set) var card:Card?
    var showingHint:Bool { card != nil }
    private var now:TimeInterval { ProcessInfo.processInfo.systemUptime }

    func received(_ video:NearbyPolicy.Video,peer:NearbyPolicy.Peer,library:Library) {
        clear()
        let engine = library.activeVideo ?? library.listener
        guard video.valid,peer.valid,let binding = engine.nearbyBinding(for:library),
              let source = engine.source,Self.matches(video,to:source) else { return }
        let request = Visit(binding:binding,video:video.presence,pin:peer.pin,name:peer.name,expires:now + 8.56)
        transport = engine
        self.library = library
        visit = request
        // Wait for the completion pill to leave. A single expiry belongs to
        // this transfer, even if two SwiftUI hosts cover one another.
        timer = Task { @MainActor [weak self] in
            do { try await Task.sleep(for:.milliseconds(560)) } catch { return }
            while !Task.isCancelled {
                guard let self,self.visit?.id == request.id else { return }
                guard let engine = self.owner(request) else { self.dismiss(request.id); return }
                if !NearbySession.shared.busy {
                    guard let next = self.project(request,engine:engine) else { self.dismiss(request.id); return }
                    if next != self.card { self.card = next }
                } else if self.card != nil { self.dismiss(request.id); return }
                do { try await Task.sleep(for:.milliseconds(200)) } catch { return }
            }
        }
    }
    private func clear() {
        timer?.cancel()
        timer = nil
        visit = nil
        transport = nil
        library = nil
        card = nil
    }
    fileprivate func dismiss(_ id:UUID) {
        if visit?.id == id { clear() }
    }
    private static func matches(_ video:NearbyPolicy.Video,to source:Media) -> Bool {
        switch video.mediaType {
        case "video":
            return source.kind == .video && source.episode == 0 && source.cid == video.cid &&
                source.bv == "BV" + String(video.bvid.dropFirst(2))
        case "bangumi":
            return source.kind == .video && source.episode == video.epId && source.season == video.seasonId &&
                (video.cid == 0 || video.cid == source.cid)
        case "live":return source.kind == .live && source.room == video.roomId
        default:return false
        }
    }
    private func owner(_ request:Visit) -> Transport? {
        let session = NearbySession.shared
        guard now < request.expires,visit?.id == request.id,session.enabled,
              session.peers.contains(where:{ $0.pin == request.pin }),UIApplication.shared.applicationState == .active,
              let library,let engine = transport,library.ready,!library.showLogin,!library.privacy.locked,
              !library.privacy.busy,!UserDefaults.standard.bool(forKey:"privateMode"),
              library.pictureOwner == nil,library.mini == nil,
              let source = engine.source,Self.matches(request.video,to:source),
              engine.nearbyBinding(for:library) == request.binding else { return nil }
        if request.binding.audioOnly {
            guard engine === library.listener,library.activeVideo == nil,library.resumedVideo == nil,
                  library.tab == 3,library.listeningNearby,library.nearbyListenConfirmed else { return nil }
        } else {
            guard library.activeVideo === engine,let seat = engine.seat.detail,engine.seat.ownsDetail else { return nil }
            if let route = library.resumedVideo,route.id != seat || route.session.engine !== engine { return nil }
        }
        return engine
    }
    fileprivate func visible(_ card:Card,in app:Library) -> Bool {
        guard library === app,let visit,visit.id == card.id,!NearbySession.shared.busy else { return false }
        return owner(visit) != nil
    }

    // Only an already playable ladder entry is eligible. A membership
    // label, advertised tier or requestable quality is not authorization.
    private func exactQuality(_ id:Int,engine:Transport) -> Streams.QualityOption? {
        guard id > 0,!engine.audioOnly,!engine.live,engine.qualities.contains(id) else { return nil }
        return engine.qualityMenu.first { $0.id == id && $0.available && !$0.requestable }
    }
    private func exactSound(_ id:Int,engine:Transport) -> Streams.Sound? {
        guard id > 0,!engine.live,!engine.compatible,!engine.checkingMP4,
              let option = engine.audioOptions.first(where:{ $0.id == id }) else { return nil }
        // Streams.selection would fall back to ordinary audio at high
        // speed, or selectSound would reset the user's rate to 1x.
        if engine.rate > Pai.premiumAudioSpeed,
           option.kind != .standard || [30250,30251,30255].contains(id) { return nil }
        return option
    }
    private func exactVoice(_ code:String,engine:Transport) -> AdaptiveVideoPolicy.VoiceMenu? {
        guard Translation.valid(code),let menu = engine.voiceMenu,menu.pending == nil,
              menu.tap(code,selected:engine.language,requested:engine.requestedLanguage,
                       available:engine.languages) == .load else { return nil }
        return menu
    }
    private func project(_ visit:Visit,engine:Transport) -> Card? {
        let source = visit.video
        var remote:[String] = []
        var local:[String] = []
        var choices:[Choice] = []
        let quality = engine.live ? engine.liveQuality : engine.quality
        let rawLabel = source.qualityText
        if !engine.audioOnly,quality > 0 {
            let id = source.qualityId
            let localLabel = engine.live ? LiveQuality.label(quality) : (Pai.quality[quality] ?? String(quality))
            let differs = id > 0 ? id != quality : !rawLabel.isEmpty && rawLabel != localLabel
            if differs {
                let target = id <= 0 ? rawLabel : engine.live ? LiveQuality.label(id) :
                    (Pai.quality[id] ?? rawLabel.or(String(id)))
                remote.append(target)
                local.append(localLabel)
                if id > 0,engine.live,let row = engine.liveQualities.first(where:{ $0.qn == id }) {
                    choices.append(.init(id:.live(id),title:"切至 " + row.desc.or(target)))
                } else if let row = exactQuality(id,engine:engine) {
                    choices.append(.init(id:.video(id),title:"切至 " + row.name))
                }
            }
        }
        let audioID = source.audioQualityId
        if !engine.live,audioID > 0,let audio = engine.currentAudio,audio.id > 0,audio.id != audioID {
            let label = engine.audioOptions.first(where:{ $0.id == audioID })?.label ??
                Pai.audioQuality[audioID] ?? source.audioText.or(String(audioID))
            remote.append(label)
            local.append(audio.label)
            if let track = exactSound(audioID,engine:engine) {
                choices.append(.init(id:.sound(audioID),title:"切至 " + engine.audioActionLabel(track)))
            }
        }
        let voice = source.audioLang.trimmed
        if source.mediaType == "video",Translation.valid(voice),voice != engine.language {
            let name = engine.languages.first(where:{ $0.id == voice })?.name ??
                source.languageText.or(voice)
            remote.append(name)
            local.append(engine.languages.first(where:{ $0.id == engine.language })?.name ?? engine.language.or("原声"))
            if exactVoice(voice,engine:engine) != nil {
                choices.append(.init(id:.language(voice),title:"切至 " + name))
            }
        }
        if !engine.audioOnly,engine.source?.episodeHidesBullets != true,let enabled = source.danmakuEnabled {
            let key = engine.live ? "liveDanmaku" : "danmaku"
            let current = UserDefaults.standard.object(forKey:key) as? Bool ?? true
            if current != enabled {
                remote.append(enabled ? "弹幕开" : "弹幕关")
                local.append(current ? "弹幕开" : "弹幕关")
                choices.append(.init(id:.danmaku(enabled),title:enabled ? "开启弹幕" : "关闭弹幕"))
            }
        }
        guard !remote.isEmpty else { return nil }
        if !engine.live,abs(source.speed - 1) >= 0.01,abs(source.speed - engine.rate) < 0.01 {
            local.append(String(format:"已同步 %g×",Double(source.speed)))
        }
        return Card(id:visit.id,headline:visit.name + " 使用 " + remote.joined(separator:" · "),
                    detail:"本机当前 " + local.joined(separator:" · "),choices:choices)
    }
    fileprivate func apply(_ choice:Choice,from displayed:Card,in app:Library) {
        guard let visit,visit.id == displayed.id,library === app else { return }
        guard !NearbySession.shared.busy,let engine = owner(visit),
              let current = project(visit,engine:engine),current == displayed,current.choices.contains(choice)
        else { dismiss(displayed.id); return }
        // Reacquire the current response and menu tokens at the tap.
        // A delayed tap must never target the new episode or another account.
        switch choice.id {
        case .video(let id):
            if let row = exactQuality(id,engine:engine) { engine.selectQuality(row,pair:visit.binding.pair) }
        case .live(let id):
            if engine.live,engine.liveQualities.contains(where:{ $0.qn == id }) { engine.switchLiveQuality(id) }
        case .sound(let id):
            if exactSound(id,engine:engine) != nil,let menu = engine.trackMenu { engine.selectSound(id,menu:menu) }
        case .language(let code):
            if let menu = exactVoice(code,engine:engine) { engine.changeLanguage(code,menu:menu) }
        case .danmaku(let enabled):
            UserDefaults.standard.set(enabled,forKey:engine.live ? "liveDanmaku" : "danmaku")
            if let next = project(visit,engine:engine),!next.choices.isEmpty { card = next; return }
        }
        dismiss(displayed.id)
    }
}

struct NearbyPreferenceBanner:View {
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    private let hint = NearbyPreferenceHint.shared
    var body:some View {
        if let card = hint.card,phase == .active,hint.visible(card,in:library) {
            VStack(alignment:.leading,spacing:4) {
                HStack(spacing:10) {
                    Image(systemName:"slider.horizontal.3").foregroundStyle(.tint)
                        .frame(width:32,height:32)
                        .background(Color.accentColor.opacity(0.12),in:.rect(cornerRadius:10))
                        .accessibilityHidden(true)
                    VStack(alignment:.leading,spacing:3) {
                        Text(card.headline).font(.subheadline.weight(.semibold)).lineLimit(2)
                        Text(card.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }.frame(maxWidth:.infinity,alignment:.leading)
                    Button { hint.dismiss(card.id) } label: {
                        Image(systemName:"xmark").frame(width:44,height:44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("关闭接力偏好提示")
                }
                if !card.choices.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing:8) {
                            ForEach(card.choices) { choice in
                                Button { hint.apply(choice,from:card,in:library) } label: {
                                    Text(choice.title).font(.footnote.weight(.medium)).lineLimit(1)
                                        .padding(.horizontal,10).padding(.vertical,7)
                                        .background(Color.accentColor.opacity(0.12),in:.capsule)
                                        .frame(minHeight:44).contentShape(Rectangle())
                                }.buttonStyle(.borderless)
                            }
                        }
                    }.scrollBounceBehavior(.basedOnSize,axes:.horizontal).scrollIndicators(.hidden)
                }
            }
            .padding(.leading,12).padding(.trailing,8).padding(.vertical,8)
            .frame(maxWidth:600).background(.regularMaterial,in:.rect(cornerRadius:17))
            .padding(.horizontal,12).padding(.top,6)
            .accessibilityElement(children:.contain)
            .accessibilityIdentifier("nearby-preference-banner")
            .accessibilityAction(.escape) { hint.dismiss(card.id) }
            .simultaneousGesture(DragGesture(minimumDistance:18).onEnded { drag in
                if drag.translation.height < -32,abs(drag.translation.width) < -drag.translation.height {
                    hint.dismiss(card.id)
                }
            })
            .id(card.id)
            .onChange(of:library.historyScope) { hint.dismiss(card.id) }
        }
    }
}
