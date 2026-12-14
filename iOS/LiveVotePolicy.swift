// GPL-3.0 · LiveVotePanel and LiveInteractionModels vote snapshot.
import Foundation

struct LiveVoteOption: Identifiable, Equatable, Sendable {
    let id: Int
    let description: String
    let percent: Double
}

struct LiveVoteInfo: Identifiable, Equatable, Sendable {
    let status: Int
    let question: String
    let options: [LiveVoteOption]
    let durationMillis: Int
    let remainingMillis: Int
    let resultText: String
    let endTimeText: String
    let interactionID: Int

    var id: String {
        interactionID > 0 ? "interaction-" + String(interactionID) : "question-" + question
    }
    var isActive: Bool { status == 4 }
}

struct LiveVoteSnapshot: Equatable, Sendable {
    let current: LiveVoteInfo?
    let history: [LiveVoteInfo]

    var votes: [LiveVoteInfo] {
        var seen = Set<String>()
        var result: [LiveVoteInfo] = []
        if let current, seen.insert(current.id).inserted { result.append(current) }
        for vote in history where seen.insert(vote.id).inserted { result.append(vote) }
        return result
    }
}

enum LiveVoteRules {
    static let refreshSeconds = 10
    static func panel(_ data: Wire) -> LiveVoteInfo? {
        guard data["code"].int == 0 else { return nil }
        return info(data["data"]["vote_info"])
    }

    static func history(_ data: Wire) -> [LiveVoteInfo] {
        guard data["code"].int == 0 else { return [] }
        return data["data"]["history"].list.compactMap(info)
    }

    static func interaction(_ event: Wire) -> LiveVoteInfo? {
        guard event["cmd"].text == "DM_INTERACTION", event["data"]["type"].int == 101 else { return nil }
        let raw = event["data"]["data"].text
        guard !raw.isEmpty, let nested = try? Wire(data: Data(raw.utf8)) else { return nil }
        let question = nested["question"].text.trimmed
        guard !question.isEmpty else { return nil }
        let options = nested["options"].list.prefix(2).compactMap { option -> LiveVoteOption? in
            let description = option["desc"].text.trimmed
            guard !description.isEmpty else { return nil }
            return LiveVoteOption(id: option["idx"].int, description: description,
                                  percent: min(1, max(0, option["percent"].real)))
        }
        guard !options.isEmpty else { return nil }
        let status = nested["status"].exists ? nested["status"].int : 4
        return LiveVoteInfo(status: status, question: question, options: options,
                            durationMillis: nested["duration"].int, remainingMillis: nested["left_duration"].int,
                            resultText: nested["result_text"].text, endTimeText: nested["etime_str"].text,
                            interactionID: nested["interaction_id"].int)
    }

    static func announcement(_ vote: LiveVoteInfo) -> String {
        let options = vote.options.map { $0.description + " " + String(Int(($0.percent * 100).rounded())) + "%" }.joined(separator: " / ")
        let suffix = vote.remainingMillis > 0 ? "｜剩余 " + String(vote.remainingMillis / 1000) + "s" : ""
        return "投票：" + vote.question + "｜" + options + suffix
    }

    static func followCount(_ event: Wire) -> Int? {
        guard event["cmd"].text == "DM_INTERACTION", event["data"]["type"].int == 103 else { return nil }
        let raw = event["data"]["data"].text
        guard !raw.isEmpty, let nested = try? Wire(data: Data(raw.utf8)) else { return nil }
        let count = nested["cnt"].int
        return count > 0 ? count : nil
    }

    static func info(_ row: Wire) -> LiveVoteInfo? {
        let question = row["question"].text.trimmed
        guard !question.isEmpty else { return nil }
        let options = row["options"].list.compactMap { option -> LiveVoteOption? in
            let description = option["desc"].text.trimmed
            guard !description.isEmpty else { return nil }
            let percent = min(1, max(0, option["percent"].real))
            return LiveVoteOption(id: option["idx"].int, description: description, percent: percent)
        }
        return LiveVoteInfo(status: row["status"].int, question: question, options: options,
                            durationMillis: row["duration"].int, remainingMillis: row["left_duration"].int,
                            resultText: row["result_text"].text, endTimeText: row["etime_str"].text,
                            interactionID: row["interaction_id"].int)
    }
}

#if os(iOS)
import SwiftUI

struct LiveVotePanel: View {
    let room: Int
    var live: LiveVoteInfo? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var snapshot = LiveVoteSnapshot(current: nil, history: [])
    @State private var loading = false
    @State private var error: String?

    private var votes: [LiveVoteInfo] {
        var all = snapshot.votes
        if let live, !all.contains(where: { $0.id == live.id }) { all.insert(live, at: 0) }
        return all
    }

    var body: some View {
        NavigationStack {
            Group {
                if loading && votes.isEmpty {
                    ProgressView("加载投票")
                } else if votes.isEmpty {
                    ContentUnavailableView("暂无投票", systemImage: "chart.bar.xaxis",
                                           description: Text(error ?? "主播发起投票后会显示在这里"))
                } else {
                    List {
                        ForEach(votes) { vote in
                            LiveVoteCard(vote: vote)
                        }
                    }
                }
            }
            .navigationTitle("直播投票")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") }
                        .disabled(loading || room == 0)
                }
            }
            .refreshable { await load() }
            .task {
                await load()
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(LiveVoteRules.refreshSeconds))
                    if Task.isCancelled { break }
                    await load()
                }
            }
        }
    }

    private func load() async {
        guard room > 0 else { error = "房间号不可用"; return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            snapshot = try await Service.shared.liveVoteSnapshot(room: room)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct LiveVoteCard: View {
    let vote: LiveVoteInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(vote.question).font(.headline)
                Spacer()
                Text(vote.isActive ? "进行中" : (vote.resultText.isEmpty ? "已结束" : vote.resultText))
                    .font(.caption).foregroundStyle(vote.isActive ? .orange : .secondary)
            }
            if vote.options.isEmpty {
                Text("暂无选项").font(.footnote).foregroundStyle(.secondary)
            } else {
                ForEach(vote.options) { option in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(option.description).font(.subheadline)
                            Spacer()
                            Text(String(Int((option.percent * 100).rounded())) + "%")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        ProgressView(value: option.percent).tint(.orange)
                    }
                }
            }
            let timing = timingLine
            if !timing.isEmpty {
                Text(timing).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private var timingLine: String {
        if vote.isActive, vote.remainingMillis > 0 {
            return "剩余 " + String(vote.remainingMillis / 1000) + " 秒"
        }
        if !vote.endTimeText.isEmpty { return "结束于 " + vote.endTimeText }
        return ""
    }
}
#endif
