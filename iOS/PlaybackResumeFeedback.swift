// GPL-3.0 · PlaybackResumeFeedback and PartResumeNoticeChip.
import SwiftUI

struct AudioContinuePrompt:View {
    let engine:Transport
    let action:PlaybackAudioHandoff.Manual.Action
    var body:some View {
        HStack(spacing:4) {
            Button {
                engine.answerAudioContinue(action,resume:true)
            } label: {
                HStack(spacing:8) {
                    Image(systemName:"play.circle.fill").font(.title3)
                    VStack(alignment:.leading,spacing:1) {
                        Text(action.message).font(.caption)
                        Text("用" + action.label + "继续播放").font(.footnote.bold())
                    }.lineLimit(2).minimumScaleFactor(0.8)
                }.padding(.leading,12).frame(minHeight:44).contentShape(Rectangle())
            }.accessibilityIdentifier("pai-audio-continue")
            Button {
                engine.answerAudioContinue(action,resume:false)
            } label: {
                Image(systemName:"xmark").font(.caption.bold()).frame(width:44,height:44).contentShape(Rectangle())
            }.accessibilityLabel("保持暂停并关闭提示").accessibilityIdentifier("pai-audio-dismiss")
        }
        .buttonStyle(.borderless).foregroundStyle(.white)
        .background(.black.opacity(0.82),in:.rect(cornerRadius:12))
        .accessibilityElement(children:.contain)
    }
}

struct PlaybackResumeFeedback:View {
    typealias Notice = PlaybackResumeNoticePolicy
    let engine:Transport
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.displayScale) private var scale
    @AppStorage(Notice.key) private var parts = true
    @AppStorage("privateMode") private var hidden = false
    @AppStorage("remember") private var remember = true
    @AppStorage("cloudResume") private var remote = true
    @State private var shift:CGFloat = 0
    @State private var dragging = false
    private func chip(_ note:Notice.PartNotice) -> some View {
        Button {
            guard !dragging,shift == 0 else { return }
            engine.openResumePart(note)
        } label: {
            Label("上次看到第 \(note.number) P，点击跳转",systemImage:"arrow.uturn.forward.circle.fill")
                .font(.subheadline.weight(.medium)).lineLimit(2)
                .foregroundStyle(.white).padding(.horizontal,13).padding(.vertical,9)
                .background(.black.opacity(0.72),in:Capsule()).frame(minHeight:44)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain).offset(x:shift)
        .accessibilityIdentifier("player.resume.part")
        .accessibilityAction(named:Text("关闭提示")) { engine.dismissResumePart(note) }
        .highPriorityGesture(DragGesture(minimumDistance:8).onChanged { gesture in
            dragging = true
            shift = min(0,gesture.translation.width)
        }.onEnded { gesture in
            let delta = gesture.translation
            if abs(delta.width) > abs(delta.height),delta.width*max(1,scale) <= -96 {
                engine.dismissResumePart(note)
            }
            shift = 0
            dragging = false
        })
        .onDisappear { shift = 0; dragging = false }
        .task(id:note.id) {
            let delay = engine.resumePartDelay(note,voiceOver:voiceOver)
            do { try await Task.sleep(for:.seconds(delay)) } catch { return }
            if !Task.isCancelled { engine.dismissResumePart(note) }
        }
    }
    var body:some View {
        if phase == .active,!hidden,remember,engine.canShowResumeNotice {
            VStack(spacing:4) {
                if parts && remote,let note = engine.resumeNotices.part {
                    chip(note).id(note.id)
                }
                if let welcome = engine.resumeNotices.welcome {
                    Text("欢迎回来，已为你定位至 " + Format.clock(welcome.seconds))
                        .font(.footnote.weight(.medium)).foregroundStyle(.white)
                        .padding(.horizontal,12).padding(.vertical,7)
                        .background(.black.opacity(0.72),in:RoundedRectangle(cornerRadius:9))
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("player.resume.saved")
                        .task(id:welcome.id) {
                            let delay = engine.resumeWelcomeDelay(welcome)
                            do { try await Task.sleep(for:.seconds(delay)) } catch { return }
                            if !Task.isCancelled { engine.clearResumeWelcome(welcome) }
                        }
                }
            }
            .padding(.horizontal,12).padding(.top,44)
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
        }
    }
}
