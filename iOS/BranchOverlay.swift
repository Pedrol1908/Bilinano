// GPL-3.0 · InteractiveChoiceOverlay, adapted to AVPlayer's aspect-fit viewport.
import SwiftUI

// Center each row independently, keeping choice order and wider tap targets.
private struct BranchRows:Layout {
    private func rows(_ width:CGFloat?,_ subviews:Subviews) -> StoryChoiceRows {
        let sizes = subviews.map { view in
            let ideal = view.sizeThatFits(.unspecified)
            guard let width,ideal.width > width else { return ideal }
            return view.sizeThatFits(ProposedViewSize(width:width,height:nil))
        }
        return StoryChoiceRows(sizes,width:width)
    }
    func sizeThatFits(proposal:ProposedViewSize,subviews:Subviews,cache:inout ()) -> CGSize {
        rows(proposal.width,subviews).size
    }
    func placeSubviews(in bounds:CGRect,proposal:ProposedViewSize,subviews:Subviews,cache:inout ()) {
        let layout = rows(bounds.width,subviews)
        for (view,rect) in zip(subviews,layout.frames) {
            view.place(at:CGPoint(x:bounds.minX + rect.midX,y:bounds.minY + rect.midY),
                       anchor:.center,proposal:ProposedViewSize(rect.size))
        }
    }
}

struct BranchOverlay: View {
    let engine:Transport
    let question:StoryQuestion
    @Environment(\.dynamicTypeSize) private var type
    @State private var listMode = false

    var body:some View {
        GeometryReader { geo in
            let hotspots = question.coordinates && !type.isAccessibilitySize && geo.size.height >= 160 && geo.size.width >= 240
            ZStack {
                if hotspots && !listMode {
                    Color.black.opacity(0.24)
                    locations(geo.size)
                    header(hotspots).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top).padding(8)
                } else {
                    ViewThatFits(in:.vertical) {
                        options(hotspots).fixedSize(horizontal:false,vertical:true)
                        ScrollView { options(hotspots) }.scrollBounceBehavior(.basedOnSize)
                    }
                    .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.bottom)
                    .padding(.horizontal,12).padding(.top,8)
                    .padding(.bottom,geo.size.height >= 320 ? 56 : 8)
                }
            }
            .contentShape(Rectangle())
            .foregroundStyle(.white)
            .disabled(engine.storySwitching)
            .overlay { if engine.storySwitching { ProgressView().tint(.white).padding(14).background(.black.opacity(0.75),in:Circle()) } }
        }
        .onChange(of:question.id) { listMode = false }
    }

    private func header(_ hotspots:Bool) -> some View {
        HStack(spacing:8) {
            Text(engine.choiceFailure ?? question.title).font(.subheadline.bold())
                .lineLimit(type.isAccessibilitySize ? nil : (engine.choiceFailure == nil ? 1 : 2))
            if let value = engine.storySeconds {
                Text("\(value) 秒").monospacedDigit().font(.caption.bold()).fixedSize()
            }
            if hotspots {
                Button { listMode.toggle() } label: {
                    Image(systemName:listMode ? "scope":"list.bullet").frame(width:44,height:44)
                }.accessibilityLabel(listMode ? "按视频位置显示":"按列表显示")
            }
            Button { engine.dismissStory() } label: {
                Image(systemName:"xmark").frame(width:44,height:44)
            }.accessibilityLabel("关闭剧情选项")
        }
        .buttonStyle(.plain)
        .padding(.leading,12).background(.black.opacity(0.86),in:.rect(cornerRadius:12))
    }

    private func options(_ hotspots:Bool) -> some View {
        VStack(spacing:10) {
            header(hotspots)
            BranchRows {
                ForEach(question.choices) { choice in option(choice) }
            }
        }
    }

    private func option(_ choice:StoryChoice) -> some View {
        Button { engine.choose(choice,question:question.id) } label: {
            Text(choice.title + (choice.isDefault ? "（默认）" : ""))
                .font(.subheadline.bold())
                .multilineTextAlignment(choice.alignment == 1 ? .leading : choice.alignment == 3 ? .trailing : .center)
                .padding(.horizontal,16).padding(.vertical,10)
                .frame(minWidth:44,minHeight:44)
                .background(Color.accentColor.opacity(0.88),in:.rect(cornerRadius:8))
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
