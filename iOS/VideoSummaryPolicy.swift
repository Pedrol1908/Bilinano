// GPL-3.0 · AiSummaryFetchPolicy, AiSummaryRetryPolicy and AiSummaryUiPolicy
import Foundation

enum VideoSummaryPolicy {
    struct Visit:Identifiable,Sendable {
        let id = UUID()
        let item:Media
        let scope:HistoryScope
        let seat:UUID
        init?(_ item:Media,scope:HistoryScope,seat:UUID) {
            guard item.kind == .video,item.episode == 0,!item.bv.trimmed.isEmpty,item.cid > 0 else { return nil }
            self.item = item
            self.scope = scope
            self.seat = seat
        }
        var fields:[String:String] {
            var values = ["bvid":item.bv,"cid":String(item.cid)]
            if item.mid > 0 { values["up_mid"] = String(item.mid) }
            return values
        }
        func owns(_ source:Media?,seat:UUID?,scope:HistoryScope,loggedIn:Int?) -> Bool {
            guard seat == self.seat,self.scope.accepts(scope,loggedIn:loggedIn),let source else { return false }
            return source.kind == .video && source.episode == 0 && item.bv == source.bv &&
                item.aid == source.aid && item.cid == source.cid
        }
    }
    struct Content:Equatable,Sendable {
        let summary:String
        let outline:[VideoNoteOutline]
    }
    enum State:Equatable,Sendable {
        case loading,available(Content),queued,noSpeech,empty,unsupported,unauthorized
        case apiError,retryable,failure
    }
    struct HTTPFailure:Error { let status:Int }
    static func response(_ data:Wire) -> State {
        // Service has already checked the root code. This is data.code.
        switch data["code"].int {
        case 1:
            switch data["stid"].text.trimmed {
            case "0":return .queued
            case "":return .noSpeech
            default:return .empty
            }
        case -1:return .unsupported
        case 0:break
        default:return .empty
        }
        let model = data["model_result"]
        let text = model["summary"].text.trimmed
        let rows = model["outline"].list.compactMap { group -> VideoNoteOutline? in
            let title = group["title"].text.trimmed
            let parts = group["part_outline"].list.compactMap { part -> VideoNoteOutlinePart? in
                let content = part["content"].text.trimmed
                guard !content.isEmpty else { return nil }
                return .init(seconds:max(0,part["timestamp"].int),content:content)
            }
            guard !title.isEmpty || !parts.isEmpty else { return nil }
            return .init(seconds:max(0,group["timestamp"].int),title:title,parts:parts)
        }
        if text.isEmpty && rows.isEmpty { return .empty }
        return .available(Content(summary:text,outline:rows))
    }
    // Cancellation is terminal and carries no failure prompt. A Bilibili
    // business code (including -412) is never treated as an HTTP status.
    static func failure(_ error:Error) -> State? {
        if error is CancellationError { return nil }
        if let issue = error as? HTTPFailure {
            switch issue.status {
            case 408,412,425,429,500...599:return .retryable
            default:return .failure
            }
        }
        if let issue = error as? URLError {
            switch issue.code {
            case .cancelled:return nil
            case .timedOut,.networkConnectionLost,.cannotFindHost,.cannotConnectToHost,
                 .dnsLookupFailed,.notConnectedToInternet,.resourceUnavailable,.badServerResponse:
                return .retryable
            default:return .failure
            }
        }
        if let issue = error as? Failure {
            if issue.code == -101 { return .unauthorized }
            if issue.code != 0 { return .apiError }
        }
        return .failure
    }
    struct Retry {
        private static let seconds = [3,8,15,30,60,120]
        private(set) var queued = 0
        private(set) var requests = 0
        mutating func schedule(_ state:State,background:Bool) -> Int? {
            let index:Int
            switch state {
            case .queued where queued < Self.seconds.count:
                index = queued
                queued += 1
            case .retryable where requests < 2:
                index = requests
                requests += 1
            default:return nil
            }
            return max(Self.seconds[index],background ? 15 : 0)
        }
    }
    struct Prompt:Equatable {
        enum Tone { case info,muted,warning }
        let title,message:String
        let tone:Tone
        let action:String?
        init(_ title:String,_ message:String,_ tone:Tone,_ action:String? = nil) {
            self.title = title
            self.message = message
            self.tone = tone
            self.action = action
        }
    }
    static func prompt(_ state:State,next:Int?) -> Prompt? {
        switch state {
        case .available:return nil
        case .loading:return Prompt("AI 总结加载中","正在获取这条视频的 AI 总结。",.info)
        case .queued:
            if let next { return Prompt("AI 总结生成中","这条视频还在排队，\(next) 秒后自动重新获取。",.info) }
            return Prompt("AI 总结暂未生成完成","这条视频仍在排队，稍后可以重新获取。",.muted,"重新获取")
        case .noSpeech:return Prompt("暂未识别到可总结语音","这条视频可能语音较少，目前没有生成 AI 总结。",.muted)
        case .empty:return Prompt("当前没有 AI 总结","这条视频暂时没有可展示的 AI 总结内容。",.muted)
        case .unsupported:return Prompt("当前视频暂不支持 AI 总结","哔哩哔哩暂未为该视频提供 AI 总结。",.muted)
        case .unauthorized:return Prompt("登录后可查看 AI 总结","请先登录，再打开这条视频的 AI 总结。",.muted)
        case .retryable:
            if let next { return Prompt("AI 总结请求中断","\(next) 秒后将自动重试。",.info) }
            return Prompt("AI 总结加载失败","网络连接中断或请求受到限制，请稍后再试。",.warning,"重试")
        case .apiError,.failure:
            return Prompt("AI 总结暂时不可用","这次请求没有成功返回结果，请稍后再试。",.warning,"重试")
        }
    }
    struct Part:Equatable,Sendable {
        let index,count:Int
        init(_ cid:Int,in pages:[Int]) {
            index = pages.firstIndex(of:cid) ?? 0
            count = max(1,pages.count)
        }
    }
    static func timestamp(_ seconds:Int) -> String { VideoNote.stamp(seconds) }
    static func target(_ seconds:Int,duration:Double) -> Double? {
        guard seconds >= 0,duration.isFinite,duration > 0,Double(seconds) < duration else { return nil }
        return Double(seconds)
    }
}
