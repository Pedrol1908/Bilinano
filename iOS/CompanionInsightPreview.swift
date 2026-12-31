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
    let batch:Policy.Batch?
    let paused:Bool
    let pause,resume:() -> Void
    let select:(Policy.Kind?) -> Void
    let seek:(Int) -> Void
    @State private var expanded = false

    @ViewBuilder private func progress(_ batch:Policy.Batch) -> some View {
        let total = batch.numbers.count
        let missing = batch.outstanding.count
        let loaded = batch.loaded
        let title = paused ? "已暂停" : "正在读取"
        Text(batch.scope).foregroundStyle(.secondary)
        ProgressView(value:Double(batch.done),total:Double(total)) {
            Text("\(title) · \(kind.rawValue)")
        } currentValueLabel: {
            Text("已处理 \(batch.done)/\(total) \(batch.unit)").monospacedDigit()
        }
        .accessibilityIdentifier("companion-sampling-progress")
        Text("成功 \(loaded) \(batch.unit) · 失败 \(batch.failed.count) \(batch.unit) · 待处理 \(total-batch.done) \(batch.unit)")
            .monospacedDigit().foregroundStyle(.secondary)
        problems(batch)
        if paused {
            Text("仅在本页保留已读部分。切换视频、退到后台或关闭伴读后将清除。")
                .foregroundStyle(.secondary)
            Button("继续读取 \(missing) \(batch.unit)",systemImage:"play.fill",action:resume)
                .accessibilityIdentifier("companion-sampling-resume")
        } else if batch.done < total {
            Button("暂停读取",systemImage:"pause.fill",action:pause)
                .accessibilityIdentifier("companion-sampling-pause")
        }
    }
    @ViewBuilder private func problems(_ batch:Policy.Batch) -> some View {
        ForEach(batch.issues,id:\.self) { issue in
            Label(issue,systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
        }
    }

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
                if let batch,!batch.failed.isEmpty {
                    problems(batch)
                    Button("仅补读失败的 \(batch.failed.count) \(batch.unit)",systemImage:"arrow.triangle.2.circlepath",action:resume)
                        .accessibilityIdentifier("companion-sampling-retry-missing")
                }
                if sample.ready { excerpts(sample) }
                Button("全部重新读取",systemImage:"arrow.clockwise") { select(kind) }
                Button("返回对话，不附带样本") { select(nil) }
            } else {
                if let batch,!batch.numbers.isEmpty { progress(batch) }
                else { ProgressView("正在准备\(kind.rawValue)…") }
                Button("取消读取",systemImage:"xmark") { select(nil) }
                    .accessibilityIdentifier("companion-sampling-cancel")
            }
        }.buttonStyle(.borderless).font(.footnote).privacySensitive()
    }
}
