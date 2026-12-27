// GPL-3.0 · VideoPlayerMenuEntries, DanmakuPoolSheet, VideoPlayerOverlay.
// AVKit keeps control of the system video layer. A standard sheet on the
// fullscreen controller reuses the detail player's existing SwiftUI tools.
import SwiftUI
import AVKit

struct NativePlaybackPanel:View {
    enum Destination {
        case menu(FullscreenTool)
        case compose(DanmakuComposerPolicy.Visit)
        case login
    }
    let engine:Transport
    let visit:FullscreenMenu.Visit
    let video:Media
    let destination:Destination
    let active:() -> Bool
    let restored:DanmakuComposerPolicy.Draft?
    let draft:(DanmakuComposerPolicy.Saved?) -> Void
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var privateMode = false
    @State private var login = false

    private var valid:Bool {
        guard active(),engine.nativeToolVisit == visit,engine.nativeToolOwner === library,
              video.key == visit.key,video.aid == visit.aid else { return false }
        switch destination {
        case .menu(let tool):
            switch tool.action {
            case .notes:return !privateMode && !engine.offline && visit.aid > 0
            case .timer,.danmakuSettings:return true
            case .clip:return !privateMode && tool.current(engine,library)
            default:return tool.current(engine,library)
            }
        case .compose(let composer):
            guard !privateMode,let user = library.account?.id else { return false }
            return composer.source == engine.postingTarget(for:video,user:user)
        case .login:return library.account == nil && !privateMode
        }
    }
    private func notes() -> some View {
        let part = VideoSummaryPolicy.Part(video.cid,in:engine.parts.map(\.id))
        let stamp = Int(exactly:engine.surfaceClock.rounded(.down)) ?? 0
        return VideoNoteSheet(item:video,time:max(0,stamp),summaryPart:part,frameValid:{ valid },timestampProvider:{
            guard valid,phase == .active,let seconds = Int(exactly:engine.surfaceClock.rounded(.down)),seconds >= 0 else {
                return nil
            }
            return VideoNoteStamp(seconds:seconds,cid:video.cid,index:part.index,cidCount:part.count,
                                  label:VideoNote.stamp(seconds))
        })
    }
    @ViewBuilder private func menu(_ tool:FullscreenTool) -> some View {
        switch tool.action {
        case .pool:
            FullscreenPoolView(tool:tool,engine:engine) {
                guard valid,phase == .active,!privateMode,library.account == nil,!engine.offline else { return }
                login = true
            }
            .sheet(isPresented:$login) { LoginPage() }
        case .info:PlaybackInformationPanel(engine:engine)
        case .clip:
            if let clip = tool.clip { PlayerClipStudio(engine:engine,session:clip,title:video.title) }
        case .notes:notes()
        case .cover:FullscreenCover(tool:tool,engine:engine)
        case .download:CachePicker(item:video,parts:engine.parts)
        case .timer,.danmakuSettings:
            NavigationStack {
                Group {
                    if tool.action == .timer {
                        List { TimerAction(engine:engine) }
                            .navigationTitle("定时关闭")
                    } else {
                        BulletPreferences(engine:engine)
                    }
                }.toolbar {
                    ToolbarItem(placement:.confirmationAction) { Button("完成") { dismiss() } }
                }
            }
        default:EmptyView()
        }
    }
    var body:some View {
        PrivacyGate {
            if valid {
                switch destination {
                case .login:LoginPage()
                case .menu(let tool):menu(tool)
                case .compose(let composer):
                    SendBullet(item:video,engine:engine,visit:composer,nativeVisit:visit,restored:restored,
                        changed:{ value in
                            if valid { draft(.init(source:composer.source,draft:value)) }
                        },finish:{ sent in
                            if sent { draft(nil) }
                            dismiss()
                        })
                }
            } else {
                Color.clear
            }
        }
        .onChange(of:valid,initial:true) { _,current in if !current { dismiss() } }
    }
}
