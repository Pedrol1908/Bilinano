// GPL-3.0 · AssistantIntelligentUi, AssistantMarkdownComponents and VideoFreeAiChatSheet.
import SwiftUI

struct CompanionCardView:View {
    typealias Card = CompanionCardPolicy.Card
    typealias Action = CompanionCardPolicy.Action
    typealias Item = CompanionCardPolicy.Item
    let card:Card
    let canAsk:Bool
    let canSeek:Bool
    let perform:(Action) -> Void
    // Checklist changes are local to the displayed answer, never model input.
    @State private var toggled = Set<Int>()

    private func tint(_ tone:CompanionCardPolicy.Tone) -> Color {
        switch tone {
        case .neutral:return .primary
        case .accent:return .accentColor
        case .positive:return .green
        case .warning:return .orange
        case .info:return .blue
        }
    }
    @ViewBuilder private func detail(_ value:String) -> some View {
        if !value.isEmpty {
            Text(verbatim:value).font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
        }
    }
    @ViewBuilder private func action(_ value:Action?) -> some View {
        if let value {
            switch value {
            case .seek(let label,let seconds):
                Button { perform(value) } label: {
                    Label {
                        Text(verbatim:VideoNote.stamp(seconds) + " · " + label)
                    } icon: { Image(systemName:"play.circle") }
                }.buttonStyle(.bordered).disabled(!canSeek)
            case .followup(let label,_):
                Button { perform(value) } label: {
                    Label { Text(verbatim:label) } icon: { Image(systemName:"text.bubble") }
                }.buttonStyle(.bordered).disabled(!canAsk)
                    .accessibilityHint("将追问填入空白输入框，发送前需要确认")
            }
        }
    }
    private func timeline(_ item:Item) -> some View {
        HStack(alignment:.top,spacing:10) {
            if let time = item.seconds {
                Button { perform(.seek(label:item.title,seconds:time)) } label: {
                    Text(verbatim:VideoNote.stamp(time)).monospacedDigit()
                }.buttonStyle(.bordered).disabled(!canSeek)
                    .accessibilityLabel(Text("跳转至 \(VideoNote.stamp(time))"))
            } else if !item.timeLabel.isEmpty {
                Text(verbatim:item.timeLabel).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            VStack(alignment:.leading,spacing:4) {
                Text(verbatim:item.title).font(.subheadline.weight(.semibold))
                detail(item.detail)
            }.frame(maxWidth:.infinity,alignment:.leading)
        }
    }
    private func checklist(_ item:Item) -> some View {
        let done = item.checked != toggled.contains(item.id)
        return Button {
            if !toggled.insert(item.id).inserted { toggled.remove(item.id) }
        } label: {
            HStack(alignment:.top,spacing:10) {
                Image(systemName:done ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(done ? Color.accentColor : Color.secondary)
                VStack(alignment:.leading,spacing:4) {
                    Text(verbatim:item.title).foregroundStyle(.primary).strikethrough(done)
                    detail(item.detail)
                }
                Spacer(minLength:0)
            }.frame(minHeight:38).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityValue(done ? "已勾选" : "未勾选")
    }
    private func comparison(_ item:Item) -> some View {
        VStack(alignment:.leading,spacing:6) {
            HStack(alignment:.firstTextBaseline) {
                Text(verbatim:item.title).font(.subheadline.bold())
                if !item.badge.isEmpty {
                    Text(verbatim:item.badge).font(.caption).foregroundStyle(Color.accentColor)
                }
                if item.highlight { Image(systemName:"star.fill").foregroundStyle(.orange).accessibilityLabel("推荐") }
            }
            detail(item.detail)
            ForEach(item.points.indices,id:\.self) { index in
                Text(verbatim:"• " + item.points[index]).font(.subheadline)
            }
            action(item.action)
        }
    }
    private func bar(_ item:Item) -> some View {
        let maximum = card.items.compactMap(\.number).max() ?? 0
        let number = item.number ?? 0
        let display = item.value.isEmpty ? number.formatted() + card.unit : item.value
        return VStack(alignment:.leading,spacing:6) {
            HStack(alignment:.firstTextBaseline) {
                Text(verbatim:item.title)
                Spacer()
                Text(verbatim:display).fontWeight(.semibold).monospacedDigit()
            }.font(.subheadline)
            ProgressView(value:maximum > 0 ? number/maximum : 0,total:1)
                .tint(item.highlight ? Color.accentColor : Color.secondary)
                .accessibilityHidden(true)
        }.accessibilityElement(children:.combine)
    }
    private func metric(_ item:Item) -> some View {
        VStack(alignment:.leading,spacing:3) {
            Text(verbatim:item.title).font(.caption).foregroundStyle(.secondary)
            Text(verbatim:item.value).font(.headline.monospacedDigit()).foregroundStyle(tint(item.tone))
            detail(item.detail)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            Text(verbatim:card.title).font(.headline).foregroundStyle(tint(card.tone))
            detail(card.subtitle)
            if card.kind == .metrics {
                LazyVGrid(columns:[GridItem(.adaptive(minimum:110),alignment:.topLeading)],alignment:.leading,spacing:12) {
                    ForEach(card.items) { item in metric(item) }
                }
            } else if card.kind == .callout {
                if !card.body.isEmpty { Text(verbatim:card.body).textSelection(.enabled) }
                action(card.action)
            } else {
                ForEach(card.items) { item in
                    switch card.kind {
                    case .timeline:timeline(item)
                    case .comparison:comparison(item)
                    case .checklist:checklist(item)
                    case .barChart:bar(item)
                    case .actionGroup:action(item.action)
                    case .metrics,.callout:EmptyView()
                    }
                }
            }
        }
        .frame(maxWidth:.infinity,alignment:.leading).padding(12)
        .background(Color.secondary.opacity(0.08),in:.rect(cornerRadius:12))
        .accessibilityIdentifier("companion-answer-card")
    }
}
