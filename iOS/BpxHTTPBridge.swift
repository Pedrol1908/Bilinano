// GPL-3.0 · BpxQuickJsEngine.httpGet / httpRequest (711). One bridge per
// authorized invocation. Only the host document has a WebKit handler.
#if canImport(UIKit)
import WebKit

@MainActor final class BpxHTTPBridge:NSObject,WKScriptMessageHandlerWithReply {
    static let name = "bpxDetailGet"
    private let access:BpxHTTPPolicy.Access
    private let media:Bool
    private let owner:@MainActor () -> Bool
    private weak var page:WKWebView?
    private var pending:Task<Void,Never>?
    private var budget:BpxHTTPPolicy.ScriptBudget
    private var closed = false

    init(access:BpxHTTPPolicy.Access,media:Bool = false,owner:@escaping @MainActor () -> Bool) {
        self.access = access
        self.media = media
        budget = .init(media:media)
        self.owner = owner
        super.init()
    }
    func attach(to view:WKWebView) {
        page = view
        view.configuration.userContentController.addScriptMessageHandler(self,contentWorld:.defaultClient,name:Self.name)
    }
    func close() {
        guard !closed else { return }
        closed = true
        pending?.cancel()
        pending = nil
        page?.configuration.userContentController.removeScriptMessageHandler(forName:Self.name,contentWorld:.defaultClient)
        page = nil
    }
    private func current() -> Bool {
        !closed && page != nil && !UserDefaults.standard.bool(forKey:"privateMode") && owner()
    }

    func userContentController(_ controller:WKUserContentController,didReceive message:WKScriptMessage,
                               replyHandler:@escaping (Any?,String?) -> Void) {
        // Never trust worker-provided mount or credential claims. The media
        // option enables bounded, independently authorized redirects only.
        guard let page,message.webView === page,message.frameInfo.isMainFrame,message.name == Self.name,
              current(),pending == nil,budget.begin(),let raw = message.body as? String,
              let call = BpxHTTPPolicy.ScriptRequest(raw,media:media)
        else { replyHandler(nil,"BPX GET unavailable"); return }
        pending = Task { @MainActor [weak self] in
            guard let self else { replyHandler(nil,"BPX GET cancelled"); return }
            // A transport timeout also bounds each GET. Observe revocation
            // while DNS/TLS or a response is pending, not just between calls.
            let watch = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for:.milliseconds(200)) } catch { return }
                    guard !Task.isCancelled,let self else { return }
                    if !self.current() { self.pending?.cancel(); return }
                }
            }
            defer { watch.cancel(); self.pending = nil }
            do {
                let result = try await BpxHTTP.get(call.url,headers:call.headers,followRedirects:call.followRedirects,
                                                   access:self.access,current:{ self.current() })
                try Task.checkCancellation()
                let size = result.body.utf8.count
                guard self.current(),self.budget.deliver(size) else {
                    replyHandler(nil,"BPX GET unavailable")
                    return
                }
                replyHandler(result.fields,nil)
            } catch {
                // Never return a request path, header or underlying system error.
                replyHandler(nil,"BPX GET failed")
            }
        }
    }
}
#endif
