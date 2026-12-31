// SPDX-License-Identifier: GPL-3.0-or-later
// BiliPai CompanionInsightPreview.kt and VideoFreeAiChatSheet.kt.
import SwiftUI

struct CompanionPeakButtons:View {
    let peaks:[CompanionInsightPolicy.Peak]
    let seek:(Int) -> Void
    var body:some View {
        if !peaks.isEmpty {
            ScrollView(.horizontal,showsIndicators:false) {
                HStack(spacing:8) {
                    ForEach(peaks,id:\.second) { peak in
                        Button(peak.label,systemImage:"play.circle") { seek(peak.second) }
                            .accessibilityHint("跳到这处弹幕高峰")
                    }
                }.buttonStyle(.bordered).font(.subheadline.monospacedDigit())
            }
        }
    }
}

struct CompanionInsightPreview:View {
    typealias Policy = CompanionInsightPolicy
    let kind:Policy.Kind
    let sample:Policy.Sample?
    let host:String?
    let select:(Policy.Kind?) -> Void
    let seek:(Int) -> Void
    @State private var expanded = false

    private func detail(_ value:Policy.Sample) -> String {
        let scope:String
        switch value.kind {
        case .memes:scope = "附带弹幕节选和样本内出现次数，不含发送者资料。"
        case .comments,.compare:scope = "附带评论节选，不含作者资料。评论可能涉及其他分 P。"
        case .peaks:scope = "统计每个时间点起 10 秒内的普通弹幕，仅附带时间和条数。点按可跳转。"
        }
        if let host { return scope + "确认发送后，这些内容将发送到 \(host)。" }
        return scope + "尚未配置模型，可先在这里查看样本。"
    }
    @ViewBuilder private func excerpts(_ value:Policy.Sample) -> some View {
        Text(detail(value)).foregroundStyle(.secondary)
        ForEach(value.sayings,id:\.self) { line in Text(verbatim:line) }
        if !value.comments.isEmpty {
            let count = expanded ? value.comments.count : min(2,value.comments.count)
            ForEach(0..<count,id:\.self) { index in
                Text(verbatim:"\(index+1). " + value.comments[index])
            }
            if value.comments.count > 2 {
                Button(expanded ? "收起节选" : "查看全部 \(value.comments.count) 条节选") { expanded.toggle() }
            }
        }
        CompanionPeakButtons(peaks:value.peaks,seek:seek)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            if let sample {
                if sample.ready || sample.total > 0 {
                    Text(sample.summary).font(.subheadline.weight(.medium))
                }
                if let coverage = sample.coverageNotice {
                    Label(coverage,systemImage:"info.circle").foregroundStyle(.secondary)
                }
                if let notice = sample.notice { Text(notice) }
                if sample.ready { excerpts(sample) }
                if sample.notice != nil || sample.kind == .compare || sample.anchorMS != nil || sample.loaded < sample.total {
                    Button("重新读取",systemImage:"arrow.clockwise") { select(kind) }
                }
                Button("返回对话，不附带样本") { select(nil) }
            } else {
                HStack {
                    ProgressView("正在准备\(kind.rawValue)…")
                    Spacer()
                    Button("取消读取") { select(nil) }
                }
            }
        }.buttonStyle(.borderless).font(.footnote).privacySensitive()
    }
}
