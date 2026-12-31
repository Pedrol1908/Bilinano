// GPL-3.0 · BpxQuickJsEngine.httpGet (711). One bridge per authorized
// detail.companion invocation. Only the host document has a WebKit handler.
#if canImport(UIKit)
import WebKit

@MainActor final class BpxHTTPBridge:NSObject,WKScriptMessageHandlerWithReply {
    static let name = "bpxDetailGet"
    private let access:BpxHTTPPolicy.Access
    private let owner:@MainActor () -> Bool
    private weak var page:WKWebView?
    private var pending:Task<Void,Never>?
    private var remaining = 3
    private var bytes = BpxHTTPPolicy.maxBytes
    private var closed = false

    init(access:BpxHTTPPolicy.Access,owner:@escaping @MainActor () -> Bool) {
        self.access = access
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
        // The worker has no authority to choose an installation, mount, HTTP
        // method, redirect policy or credentials. Validate even host-forwarded data.
        guard let page,message.webView === page,message.frameInfo.isMainFrame,message.name == Self.name,
              current(),pending == nil,remaining > 0,bytes > 0,
              let raw = message.body as? String,raw.utf8.count <= 8192,
              let fields = try? JSONSerialization.jsonObject(with:Data(raw.utf8)) as? [String:Any],
              fields.count == 2,let url = fields["url"] as? String,
              let headers = fields["headers"] as? [String:String],headers.count <= 2
        else { replyHandler(nil,"BPX GET unavailable"); return }
        remaining -= 1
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
                let result = try await BpxHTTP.get(url,headers:headers,access:self.access,current:{ self.current() })
                try Task.checkCancellation()
                let size = result.body.utf8.count
                guard self.current(),size <= self.bytes else {
                    self.bytes = 0
                    replyHandler(nil,"BPX GET unavailable")
                    return
                }
                self.bytes -= size
                replyHandler(result.fields,nil)
            } catch {
                // Never return a request path, header or underlying system error.
                replyHandler(nil,"BPX GET failed")
            }
        }
    }
}
#endif
