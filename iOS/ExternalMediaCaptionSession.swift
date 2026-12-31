// SPDX-License-Identifier: GPL-3.0-or-later
// ExternalMediaPlayerScreen.kt. Remote tracks are scoped to this scene.
// Selecting a track, including an extension default, never starts a request.
import Foundation
import Observation

@MainActor @Observable final class ExternalMediaCaptionSession {
    struct Offer:Identifiable,Equatable,Sendable {
        let id = UUID()
        let generation:UUID
        let caption:Int
        let source:ExternalMediaTracks.Remote
    }
    private(set) var generation = UUID()
    private(set) var active:Offer?
    private(set) var issue:String?
    private var cues:ExternalMediaTracks.CueIndex?
    @ObservationIgnored private var task:Task<Void,Never>?
    var loading:Bool { active != nil && cues == nil && issue == nil }
    var loaded:Bool { cues != nil }

    func reset() {
        generation = UUID()
        active = nil
        issue = nil
        cues = nil
        task?.cancel()
        task = nil
    }
    func text(for track:ExternalMediaTracks.Caption,at clock:Double) -> String? {
        guard let active,active.caption == track.id,active.source == track.remote else { return nil }
        return cues?.text(at:clock)
    }

    // A one-shot grant is consumed on acceptance. A stale dialog cannot
    // authorize a second request after replacing a route or repeating a URL.
    func accept(_ offer:Offer,track:ExternalMediaTracks.Caption?) {
        guard offer.generation == generation,track?.id == offer.caption,track?.remote == offer.source,
              !loading else { return }
        reset()
        active = offer
        task = Task { [weak self] in
            do {
                let parsed = try await Self.fetch(offer.source)
                guard let self,self.active == offer,!Task.isCancelled else { return }
                self.cues = parsed
                self.task = nil
            } catch {
                guard let self,self.active == offer,!Task.isCancelled else { return }
                self.issue = (error as? Failure)?.message ?? "外部字幕读取失败。"
                self.task = nil
            }
        }
    }
    private nonisolated static func fetch(_ source:ExternalMediaTracks.Remote) async throws -> ExternalMediaTracks.CueIndex {
        try Task.checkCancellation()
        guard let url = BpxMenuPolicy.mediaURL(source.url.absoluteString),url == source.url else {
            throw Failure("外部字幕地址不可用。")
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 35
        let client = URLSession(configuration:configuration)
        defer { client.invalidateAndCancel() }
        return try await withTaskCancellationHandler(operation:{
            var request = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData)
            request.httpShouldHandleCookies = false
            try Task.checkCancellation()
            let (stream,raw) = try await client.bytes(for:request,delegate:NoExternalRedirect())
            guard let response = raw as? HTTPURLResponse,response.statusCode == 200,response.url == url else {
                throw Failure("字幕服务器未直接返回可用文件。")
            }
            let limit = CaptionDocument.limit
            let oversized = Failure("外部字幕超过 8 MB。")
            guard response.expectedContentLength <= Int64(limit) else { throw oversized }
            var data = Data()
            for try await byte in stream {
                guard data.count < limit else { throw oversized }
                if data.count % 4096 == 0 { try Task.checkCancellation() }
                data.append(byte)
            }
            try Task.checkCancellation()
            return try source.decode(data)
        },onCancel:{ client.invalidateAndCancel() })
    }
}
