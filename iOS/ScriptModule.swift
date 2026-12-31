// GPL-3.0 · BiliPaiJsPluginModels, BiliPaiJsModuleResultCache and BiliPaiJsRuntime
import Foundation
import CryptoKit

struct PaiScript: Codable, Identifiable, Hashable {
    let source, id, title: String
    let metadata: Data
    var manifest: Wire { (try? Wire(data:metadata)) ?? Wire() }
    var options: [Wire] { manifest["modules"].list }
    var permissions: [String] { manifest["permissions"].list.map(\.text) }
    var storeKey: String { "js." + SHA256.hash(data:Data(source.utf8)).map { String(format:"%02x",$0) }.joined() }
    static let supported = Set(["PLUGIN_STORAGE","EXTERNAL_MEDIA_PLAYBACK","DANMAKU_STREAM"])
    init(source:String,metadata:Data) throws {
        let data = try Wire(data:metadata)
        let identifier = data["id"].text, name = data["title"].text.trimmed
        guard !source.isEmpty, source.utf8.count <= 524288,metadata.count <= 65536,
              identifier.range(of:"^[A-Za-z0-9_.-]{1,64}$",options:.regularExpression) != nil,
              !name.isEmpty, (1...32).contains(data["modules"].list.count),
              !data["requiredApi"].exists || (1...2).contains(data["requiredApi"].int)
        else { throw Failure("无效的 BiliPaiPlugin 清单或插件版本过高") }
        if data["permissions"].exists && !data["permissions"].isList { throw Failure("权限清单无效") }
        let requested = Set(data["permissions"].list.map(\.text))
        let unsupported = requested.subtracting(Self.supported)
        if !unsupported.isEmpty { throw Failure("此版本暂不提供权限 " + unsupported.sorted().joined(separator:"、")) }
        func validFunction(_ raw:String) -> Bool {
            raw.range(of:"^[A-Za-z_$][A-Za-z0-9_$]{0,63}$",options:.regularExpression) != nil &&
                !["constructor","__proto__","prototype"].contains(raw)
        }
        for key in ["detailFunctionName","danmakuFunctionName"] where !data[key].text.isEmpty {
            guard validFunction(data[key].text) else { throw Failure("无效的详情或弹幕函数") }
        }
        for module in data["modules"].list {
            guard validFunction(module["functionName"].text), !module["title"].text.trimmed.isEmpty,
                  ["","grid","list"].contains(module["layout"].text),module["params"].list.count <= 24,
                  module["kind"].text != "feed",module["cacheDuration"].int >= 0 else { throw Failure("无效或不支持的模块") }
            var seen = Set<String>()
            for arg in module["params"].list {
                let key = arg["name"].text
                guard validFunction(key),seen.insert(key).inserted,["","count","text","enum","page","offset"].contains(arg["type"].text)
                else { throw Failure("模块参数名称或类型无效") }
            }
        }
        self.source = source; self.metadata = metadata; self.id = identifier; self.title = name
    }
    static func parameters(_ params:[Wire], values:[String:String], page:Int, offset:Int) -> [String:Any] {
        var result = [String:Any]()
        for arg in params {
            let key = arg["name"].text
            let raw = values[key] ?? arg["defaultValue"].text.or(arg["options"].list.first?["value"].text ?? "")
            switch arg["type"].text {
            case "page": result[key] = page
            case "offset": result[key] = offset
            case "count": result[key] = min(100,max(1,Int(raw) ?? 20))
            default: result[key] = raw
            }
        }
        return result
    }
    static func playable(_ raw:String) -> URL? {
        guard raw.count <= 4096, let url = URL(string:raw), url.scheme == "https", let host = url.host?.lowercased(),
              host.contains("."), !host.hasSuffix(".local"), !host.hasSuffix(".localhost"), !host.contains(":"),
              !host.allSatisfy({ $0.isNumber || $0 == "." }), url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { return nil }
        return url
    }
    static func streams(_ item:Wire) -> [(String,URL)] {
        var rows = [(String,URL)](), seen = Set<URL>()
        if let url = playable(item["videoUrl"].text) { rows.append(("默认线路",url)); seen.insert(url) }
        for stream in item["streams"].list {
            if let url = playable(stream["url"].text), seen.insert(url).inserted {
                rows.append((stream["title"].text.or("线路 \(rows.count+1)"),url))
            }
        }
        return rows
    }
}

#if canImport(UIKit)
import WebKit

// Each evaluation uses a non-persistent document with a network-denying CSP
// and a wall-clock limit. Only an authorized detail visit has a native GET bridge.
@MainActor final class ScriptRuntime: NSObject, WKNavigationDelegate {
    private var browser: WKWebView?
    private var http:BpxHTTPBridge?
    private var continuation: CheckedContinuation<Data,Error>?
    private var limit: Task<Void,Never>?
    private var body = ""
    private var arguments = [String:Any]()
    private var loaded = false

    private func finish(_ result:Result<Data,Error>) {
        guard let active = continuation else { return }
        continuation = nil
        limit?.cancel(); limit = nil
        http?.close()
        http = nil
        browser?.navigationDelegate = nil
        browser?.stopLoading()
        browser = nil
        active.resume(with:result)
    }
    func webView(_ webView:WKWebView,decidePolicyFor action:WKNavigationAction,decisionHandler:@escaping (WKNavigationActionPolicy)->Void) {
        decisionHandler(!loaded && action.request.url?.scheme == "about" ? .allow : .cancel)
    }
    func webViewWebContentProcessDidTerminate(_ webView:WKWebView) { finish(.failure(Failure("脚本进程已结束"))) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(.failure(error)) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(.failure(error)) }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !loaded else { return }
        loaded = true
        // Imported BPX tracks share a single deadline for boot and execution.
        if offlineLimit == nil {
            limit?.cancel()
            limit = Task { [weak self] in
                do { try await Task.sleep(for:.seconds(8)) } catch { return }
                self?.finish(.failure(Failure("脚本执行超时")))
            }
        }
        webView.callAsyncJavaScript(body,arguments:arguments,in:nil,in:.defaultClient) { [weak self] response in
            do {
                let maxBytes = self?.offlineLimit == nil ? 1_048_576 : BpxStoragePolicy.envelopeLimit
                guard let value = try response.get() as? String,value.utf8.count <= maxBytes else { throw Failure("脚本结果过大或无效") }
                self?.finish(.success(Data(value.utf8)))
            } catch { self?.finish(.failure(Failure("脚本执行失败，请检查脚本格式与可用权限"))) }
        }
    }

    private func execute(source:String, name:String, args:[String:Any], storage:[String:String] = [:], bpx:Bool = false) async throws -> Wire {
        guard !source.isEmpty,source.utf8.count <= 524288 else { throw Failure("脚本大小无效") }
        try Task.checkCancellation()
        arguments = ["moduleName":name,"payload":args,"storeInput":storage,"cookbook":bpx]
        body = """
        const state = Object.assign(Object.create(null),storeInput);
        function wrap(node) {
          if (!node) return null;
          return {node, get tagName(){return (node.tagName||'').toLowerCase()},
             get text(){return (node.textContent||'').trim()}, get html(){return node.innerHTML||''},
             attr:k=>node.getAttribute?.(String(k)), select:s=>Array.from(node.querySelectorAll(String(s)),wrap),
             selectOne:s=>wrap(node.querySelector(String(s)))};
        }
        const deny = () => {throw Error('Unavailable permission')};
        globalThis.BiliPai = {http:{get:deny,post:deny},log:()=>{},
          dom:{parse:html=>{const doc=new DOMParser().parseFromString(String(html),'text/html');
            const root=wrap(doc);root.title=doc.title;root.body=wrap(doc.body);return root}},
          storage:{get:k=>state[String(k)]??null,set:(k,v)=>{state[String(k)]=String(v)},remove:k=>{delete state[String(k)]}}};
        const result = await (async function(){
        \(source)
        const api=globalThis.BiliPaiPlugin;
        if (cookbook) return await globalThis.BPX.handlers[moduleName](payload.input,payload.settings);
        if (!moduleName) return api;
        const fn = api?.[moduleName] || globalThis[moduleName];
        if (typeof fn !== 'function') throw Error('Missing module');
        return await fn(payload);
        })();
        return JSON.stringify({value:result,storage:state});
        """
        return try await runDocument()
    }
    static func offlinePlayerTrack(_ script:BpxLocalTrack,mount:BpxLocalTrack.Mount,
                                   input:[String:Any],budget:Double,
                                   callback:BpxCallbackPolicy.Ticket? = nil,menu:BpxMenuInvocation? = nil,
                                   composer:BpxComposerPolicy.Invocation? = nil,
                                   event:(name:String,sequence:Int)? = nil,
                                    httpOwner:(@MainActor () -> HistoryScope?)? = nil,
                                   owner:@MainActor () -> HistoryScope?) async throws -> Wire {
        guard (event != nil) == (mount == .lifecycle),
              (composer != nil) == (mount == .composer),
              let entry = script.handler(mount,action:menu?.action,invocation:composer),(menu != nil) == (mount == .action),
              callback == nil || mount == .detail || mount == .action else { throw CancellationError() }
        guard budget.isFinite,budget > 0,!UserDefaults.standard.bool(forKey:"privateMode"),
              BpxLocalTrackStore.enabled.contains(where:{ $0.digest == script.digest }) else { throw CancellationError() }
        let revision = BpxLocalTrackStore.revision
        guard let initial = owner(),let row = try BpxLocalTrackStore.installed().first(where:{
            $0.enabled && $0.script.id == script.id && $0.script.digest == script.digest
        }) else { throw CancellationError() }
        let access = try BpxLocalTrackStore.httpAccess(for:script,mount:mount)
        let session:BpxStorage.Session?
        // Composer workers never receive a persistent store, even if another
        // mount on the same package has been granted that permission.
        if script.storage,composer == nil {
            session = try BpxStorage.open(scope:initial,installation:row.installation,script:script,
                                          revision:revision,permitted:true)
        } else { session = nil }
        let runner = ScriptRuntime()
        runner.offlineLimit = min(mount.timeout,budget)
        if let access {
            guard mount == .detail,script.protocolVersion == 2,!script.httpDomains.isEmpty,
                  script.panel?.subtitles == false,!script.managedSummary,session == nil,!script.storage,
                  script.actions.isEmpty,script.composer == nil,script.subscription == nil,
                  script.lifecycleEvents.isEmpty,script.trackEntry == nil,
                  let httpOwner,httpOwner() == initial else { throw CancellationError() }
            runner.http = BpxHTTPBridge(access:access) {
                revision == BpxLocalTrackStore.revision && httpOwner() == initial &&
                    (try? BpxLocalTrackStore.httpAccess(for:script,mount:mount)) == access
            }
        } else if !script.httpDomains.isEmpty { throw CancellationError() }
        let context:[String:Any]
        if let event { context = try script.event(name:event.name,sequence:event.sequence) }
        else if let composer { context = try composer.fields(for:script) }
        else if let menu { context = try menu.context(script) }
        else { context = try script.context(input,for:mount) }
        let settings:[String:Any] = event == nil ? (try BpxLocalTrackStore.options(for:script)) : [:]
        runner.arguments = ["scriptSource":script.source,"entry":entry,"lifecycle":event != nil,
                            "bpxPrefix":BpxStorage.workerPrefix,"bpxSuffix":BpxStorage.workerSuffix,
                            "bpxSeed":session?.seed as Any? ?? NSNull(),
                            "video":callback?.merging(into:context) ?? context,
                            "defaults":settings,"allowDetailGet":access != nil,"mediaGet":false,"iptvCache":false]
        runner.body = offlineWorker
        let envelope = try await runner.runDocument()
        try Task.checkCancellation()
        guard let active = owner(),active == initial,revision == BpxLocalTrackStore.revision,
              !UserDefaults.standard.bool(forKey:"privateMode") else { throw CancellationError() }
        if let access {
            guard httpOwner?() == initial,(try? BpxLocalTrackStore.httpAccess(for:script,mount:mount)) == access
            else { throw CancellationError() }
        }
        let result = try BpxStorage.result(envelope,session:session)
        guard let payload = result.valueMap else { throw Failure("扩展未返回有效内容。") }
        switch mount {
        case .lifecycle:break
        case .composer:
            guard composer != nil,session == nil else { throw CancellationError() }
        case .track:
            guard ["markers","subtitles","danmaku"].allSatisfy({ payload[$0] == nil || payload[$0] is [Any] })
            else { throw Failure("播放器轨道返回格式错误") }
        case .action:
            if session != nil {
                _ = try BpxMenuPolicy.decode(payload,clipboardWrite:script.clipboardWrite,openExternalLink:script.openExternalLink) {
                    try BpxDocumentPolicy.decode($0,imageDomains:script.imageDomains)
                }
            }
        case .detail:
            if session != nil { _ = try BpxDocumentPolicy.decode(payload,imageDomains:script.imageDomains) }
        case .control:
            guard result["action"].text == "none" ||
                BpxControl.Action(result,canControl:script.subscription?.canControl == true,
                                  duration:(input["durationSec"] as? NSNumber)?.doubleValue ?? 0) != nil
            else { throw Failure("播放控制返回格式错误") }
        }
        if let session {
            try BpxStorage.commit(session,changes:envelope.valueMap?["changes"],scope:active,
                installation:row.installation,script:script,revision:revision,permitted:script.storage)
        }
        return result
    }
    // Only the inert host page sees WebKit. An authorized worker receives a
    // private port for GET replies, separate from its final result channel.
    private static let offlineWorker = #"""
        const prefix = [
          '"use strict";',
          'for (const name of ["fetch","XMLHttpRequest","WebSocket","WebTransport","EventSource","Worker","SharedWorker","importScripts","RTCPeerConnection","BroadcastChannel","indexedDB","caches"]) {',
          '  Object.defineProperty(self,name,{value:undefined,writable:false,configurable:false});',
          '}',
          bpxPrefix
        ].join("\n");
        const suffix = bpxSuffix;
        const url=URL.createObjectURL(new Blob([prefix,"\n",scriptSource,"\n",suffix],{type:"text/javascript"}));
        let worker,channel;
        try {
          worker=new Worker(url);
          return await new Promise((resolve,reject)=>{
            worker.onerror=()=>reject(Error("Track failure"));
            worker.onmessageerror=()=>reject(Error("Track failure"));
            worker.onmessage=e=>typeof e.data==="string" ? resolve(e.data) : reject(Error("Track failure"));
            const input={entry,video,defaults,bpxSeed,lifecycle,mediaGet,iptvCache};
            if (!allowDetailGet && !mediaGet) { worker.postMessage(input); return; }
            const bridge=window.webkit.messageHandlers.bpxDetailGet;
            channel=new MessageChannel();
            let busy=false,count=0;
            channel.port1.onmessageerror=()=>reject(Error("Invalid GET"));
            channel.port1.onmessage=async event=>{
              const value=event.data;
              if (busy || ++count>3 || typeof value!=="string" || value.length>8192) {
                reject(Error("Invalid GET")); return;
              }
              busy=true;
              try { channel.port1.postMessage(await bridge.postMessage(value)); }
              catch { channel.port1.postMessage(null); }
              finally { busy=false; }
            };
            worker.postMessage(input,[channel.port2]);
          });
        } finally {
          channel?.port1.close();
          worker?.terminate();
          URL.revokeObjectURL(url);
        }
        """#
    static func mediaSource(_ row:BpxMediaAccess,mount:BpxMediaSource.Mount,
                            fields:[String:Any],plan:BpxMediaSessionPolicy.Plan,revision:String,
                            owner:@escaping @MainActor () -> Bool) async throws -> Wire {
        let script = row.source
        let current:@MainActor () -> Bool = {
            row.enabled && owner() && BpxMediaStore.revision == revision &&
                !UserDefaults.standard.bool(forKey:"privateMode")
        }
        try Task.checkCancellation()
        guard script.mounts.contains(mount),current() else { throw CancellationError() }
        let input = try script.handlerInput(fields,for:mount)
        var session:BpxStorage.Session?
        if script.officialIPTV,plan.persistent {
            // Cache loss should only cost a fresh subscription read. No seed
            // and no write capability go to an arbitrary media package.
            session = try? BpxStorage.openIPTV(scope:row.scope,installation:row.installation,script:script,
                                                revision:revision,domains:plan.domains)
        }
        let runner = ScriptRuntime()
        runner.offlineLimit = plan.timeout
        if let access = plan.http {
            guard script.usesHTTP,access.domains == row.grants[mount.slot],current() else { throw CancellationError() }
            runner.http = BpxHTTPBridge(access:access,media:true,owner:current)
        }
        runner.arguments = ["scriptSource":script.source,"entry":mount.entry,"lifecycle":false,
                            "bpxPrefix":BpxStorage.workerPrefix,"bpxSuffix":BpxStorage.workerSuffix,
                            "bpxSeed":session?.seed as Any? ?? NSNull(),"video":input,"defaults":plan.settings,
                            "allowDetailGet":false,"mediaGet":plan.http != nil,"iptvCache":session != nil]
        runner.body = offlineWorker
        let envelope = try await runner.runDocument()
        try Task.checkCancellation()
        guard current() else { throw CancellationError() }
        let result = try BpxStorage.result(envelope,session:session)
        let output = try script.output(result,for:mount,input:fields)
        try Task.checkCancellation()
        guard current() else { throw CancellationError() }
        if let session {
            try? BpxStorage.commitIPTV(session,changes:envelope.valueMap?["changes"],scope:row.scope,
                                       installation:row.installation,script:script,revision:revision,domains:plan.domains)
        }
        return output
    }
    private var offlineLimit:Double?
    private func runDocument() async throws -> Wire {
        try Task.checkCancellation()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        let view = WKWebView(frame:.zero,configuration:config)
        browser = view
        http?.attach(to:view)
        view.navigationDelegate = self
        let data:Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                let timeout = offlineLimit ?? 35
                limit = Task { [weak self] in
                    do { try await Task.sleep(for:.seconds(timeout)) } catch { return }
                    self?.finish(.failure(Failure("脚本环境启动或执行超时")))
                }
                if offlineLimit != nil {
                    // The host document is inert. Its only child can be a local
                    // blob worker, which inherits the default and connect denials.
                    view.loadHTMLString(#"<!doctype html><meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'none'; connect-src 'none'; form-action 'none'; base-uri 'none'; object-src 'none'; frame-src 'none'; worker-src blob:">"#,baseURL:nil)
                    return
                }
                view.loadHTMLString(#"<!doctype html><meta http-equiv="Content-Security-Policy" content="default-src 'none'; connect-src 'none'; form-action 'none'; base-uri 'none'; object-src 'none'; frame-src 'none'; worker-src 'none'">"#,baseURL:nil)
            }
        } onCancel: {
            Task { @MainActor in self.finish(.failure(CancellationError())) }
        }
        try Task.checkCancellation()
        return try Wire(data:data)
    }
    static func preview(_ source:String) async throws -> PaiScript {
        let value = try await ScriptRuntime().execute(source:source,name:"",args:[:])["value"]
        guard let metadata = value.valueMap else { throw Failure("未找到 BiliPaiPlugin") }
        return try PaiScript(source:source,metadata:JSONSerialization.data(withJSONObject:metadata))
    }
    static func call(_ script:PaiScript, name:String, args:[String:Any]) async throws -> Wire {
        let access = script.permissions.contains("PLUGIN_STORAGE")
        let saved = access ? UserDefaults.standard.dictionary(forKey:script.storeKey) as? [String:String] ?? [:] : [:]
        let output = try await ScriptRuntime().execute(source:script.source,name:name,args:args,storage:saved)
        if access, let next = output["storage"].valueMap as? [String:String] {
            guard try JSONEncoder().encode(next).count <= 65536 else { throw Failure("插件存储空间超过 64 KB") }
            UserDefaults.standard.set(next,forKey:script.storeKey)
        }
        guard output["value"].exists else { throw Failure("脚本未返回内容") }
        return output["value"]
    }
    static func cookbook(_ key:String, handler:String, input:[String:Any], settings:[String:Any] = [:]) async throws -> Wire {
        guard let script = Pai.samples[key + ".bpx.js"] else { throw Failure("缺少上游脚本") }
        let response = try await ScriptRuntime().execute(source:script,name:handler,args:["input":input,"settings":settings],bpx:true)
        return response["value"]
    }
}
#endif

#if DEBUG && targetEnvironment(simulator)
extension ScriptRuntime {
    static func verifyCookbook() async {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("plugin-check.txt")
        let summary:String
        do {
            let result = try await cookbook("hidden-gems-lens",handler:"rerankCandidates",
                input:["candidates":[["bvid":"A","durationSec":160,"playCount":100,"likeCount":8],
                                     ["bvid":"B","durationSec":29,"playCount":30,"likeCount":11]]])
            guard result.list.count == 1, result.list.first?["bvid"].text == "A" else { throw Failure("ranking") }
            let report = try await cookbook("comment-rep",handler:"enhanceComments",
                input:["comments":[["rpid":"1","content":"01:23 上游检查"],["rpid":"2","content":"转发抽奖"]]])
            guard report["pinnedCard"]["timestamps"].list.first?["timeSec"].int == 83,
                  report["foldRpids"].list.first?.text == "2" else { throw Failure("highlight") }
            let fixture = """
            globalThis.BiliPaiPlugin = {
                id:'test.module', title:'本机测试',requiredApi:2,modules:[{title:'示例',functionName:'read'}],
                read:({page}) => [{id:'ok',title:BiliPai.dom.parse('<b>本机</b>').selectOne('b').text+page}]
            }
            """
            let plugin = try await preview(fixture)
            let data = try await call(plugin,name:"read",args:["page":2])
            guard data.list.first?["title"].text == "本机2" else { throw Failure("DOM") }
            summary = "BPX and BiliPaiPlugin checks passed"
        } catch { summary = "Plugin check failed: " + error.localizedDescription }
        try? (summary + "\n").write(to:output,atomically:true,encoding:.utf8)
    }
}
#endif
