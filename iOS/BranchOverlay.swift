// GPL-3.0 · InteractiveChoiceOverlay, adapted to AVPlayer's aspect-fit viewport.
import SwiftUI

struct BranchOverlay: View {
    let engine:Transport
    let question:StoryQuestion
    @Environment(\.dynamicTypeSize) private var type
    @State private var listMode = false

    var body:some View {
        GeometryReader { geo in
            let hotspots = question.coordinates && !type.isAccessibilitySize && geo.size.height >= 160 && geo.size.width >= 240
            ZStack {
                Color.black.opacity(0.34)
                if hotspots && !listMode {
                    locations(geo.size)
                } else {
                    ScrollView {
                        VStack(spacing:7) {
                            ForEach(question.choices) { choice in option(choice) }
                        }.padding(.horizontal,14)
                    }.scrollBounceBehavior(.basedOnSize).padding(.top,58).padding(.bottom,8)
                }
                VStack {
                    HStack(spacing:10) {
                        Text(engine.choiceFailure ?? question.title).font(.subheadline.bold()).lineLimit(2)
                        Spacer(minLength:2)
                        if let value = engine.storySeconds {
                            Text("\(value) 秒").monospacedDigit().font(.caption.bold())
                        }
                        if hotspots {
                            Button { listMode.toggle() } label: {
                                Image(systemName:listMode ? "scope":"list.bullet").frame(width:32,height:36)
                            }.accessibilityLabel(listMode ? "按视频位置显示":"按列表显示")
                        }
                        Button("关闭") { engine.dismissStory() }.font(.subheadline).frame(minHeight:36)
                    }.padding(.horizontal,12).background(.black.opacity(0.8),in:.rect(cornerRadius:12))
                    Spacer(minLength:0)
                }.padding(8)
            }
            .foregroundStyle(.white)
            .disabled(engine.storySwitching)
            .overlay { if engine.storySwitching { ProgressView().tint(.white).padding(14).background(.black.opacity(0.75),in:Circle()) } }
        }
    }

    private func option(_ choice:StoryChoice) -> some View {
        Button { engine.choose(choice,question:question.id) } label: {
            Text(choice.title + (choice.isDefault ? "（默认）" : ""))
                .font(.subheadline.bold())
                .multilineTextAlignment(choice.alignment == 1 ? .leading : choice.alignment == 3 ? .trailing : .center)
                .padding(.horizontal,8).padding(.vertical,6)
                .frame(maxWidth:.infinity,minHeight:44)
                .background(Color.accentColor.opacity(0.94),in:.rect(cornerRadius:12))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func locations(_ size:CGSize) -> some View {
        let ratio = min(size.width / CGFloat(question.width),size.height / CGFloat(question.height))
        let dx = (size.width - CGFloat(question.width) * ratio)/2
        let dy = (size.height - CGFloat(question.height) * ratio)/2
        let width = min(168,size.width * 0.43)
        return ForEach(question.choices) { choice in
            option(choice).lineLimit(2).frame(width:width)
                .position(x:min(size.width - width/2 - 6,max(width/2 + 6,dx + CGFloat(choice.x)*ratio)),
                          y:min(size.height - 34,max(88,dy + CGFloat(choice.y)*ratio)))
        }
    }
}

#if DEBUG && targetEnvironment(simulator)
import AVKit

// The video and audio come from Android's debug assets. Only story metadata is synthetic.
struct BranchPreview: View {
    static let enabled = ProcessInfo.processInfo.arguments.contains("--branch")
    @Environment(Library.self) private var library
    @State private var engine = Transport()

    static func first() throws -> Wire {
        try Wire(data:Data(#"""
        {"edge_id":1,"edges":{"questions":[{"title":"接下来看哪一段？","start_time_r":1450,"duration":15000,"pause_video":1,"choices":[{"id":2,"option":"从头播放","native_action":"$score=9"},{"id":3,"is_default":1,"option":"跳到第 12 秒","native_action":"$score=2"}]}]}}
        """#.utf8))
    }
    static func destination(_ edge:Int) -> Wire {
        if edge == 2 { return Wire() }
        return Wire(["edge_id":edge,"story_list":[["edge_id":edge,"is_current":1,"start_pos":12000]],"is_leaf":1])
    }
    var body:some View {
        VStack {
            ZStack {
                NativePlayer(engine:engine,landscape:false)
                if let question = engine.storyPrompt { BranchOverlay(engine:engine,question:question) }
            }.aspectRatio(16/9,contentMode:.fit)
            Text("互动视频 · 分支回放测试").font(.headline)
            Text("上游演示音视频与本地测试剧情").font(.footnote).foregroundStyle(.secondary)
            Spacer()
        }
        .onDisappear { engine.stop() }
        .task {
            do {
                try engine.beginBranchTest(library)
                var paused = false
                var rejected = false
                var retried = false
                for _ in 0..<240 {
                    try await Task.sleep(for:.milliseconds(160))
                    if engine.error != nil { break }
                    if let prompt = engine.storyPrompt, engine.storySeconds != nil, engine.player.rate == 0,
                       engine.clock >= 1.4 && engine.clock < 5, prompt.preferred?.edge == 3 { paused = true }
                    if paused, !rejected, let prompt = engine.storyPrompt, let invalid = prompt.choices.first(where:{ $0.edge == 2 }) {
                        rejected = true
                        engine.choose(invalid,question:prompt.id)
                    } else if rejected, !retried, !engine.storySwitching, engine.choiceFailure != nil {
                        guard engine.story?.edge == 1, engine.storyPrompt != nil,
                              engine.story?.variables["score"] == nil, engine.player.rate == 0 else { break }
                        engine.dismissStory()
                        engine.presentStory()
                        retried = engine.storySeconds != nil && engine.choiceFailure == nil
                    }
                    if retried && engine.story?.edge == 3 && engine.story?.variables["score"] == 2 &&
                       engine.storyPrompt == nil && engine.hasAdvancingTracks && engine.clock >= 12.2 {
                        PlaybackCheck.report("Branch passed: pause, failed choice, retry, countdown, default, variable, leaf and seek. " + engine.playbackDiagnostics,name:"branch")
                        return
                    }
                }
                PlaybackCheck.report("Branch failed " + engine.playbackDiagnostics,name:"branch")
            } catch { PlaybackCheck.report("Branch test interrupted",name:"branch") }
        }
    }
}
#endif
