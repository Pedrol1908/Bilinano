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

// Each evaluation runs in a new non-persistent web process, with a network-denying
// document policy, no account data, no script message handlers and a wall-clock limit.
@MainActor final class ScriptRuntime: NSObject, WKNavigationDelegate {
    private var browser: WKWebView?
    private var continuation: CheckedContinuation<Data,Error>?
    private var limit: Task<Void,Never>?
    private var body = ""
    private var arguments = [String:Any]()
    private var loaded = false

    private func finish(_ result:Result<Data,Error>) {
        guard let active = continuation else { return }
        continuation = nil
        limit?.cancel(); limit = nil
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
                guard let value = try response.get() as? String,value.utf8.count <= 1_048_576 else { throw Failure("脚本结果过大或无效") }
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
                                   callback:BpxCallbackPolicy.Ticket? = nil,menu:BpxMenuInvocation? = nil) async throws -> Wire {
        guard let entry = script.handler(mount,action:menu?.action),(menu != nil) == (mount == .action),
              callback == nil || mount == .detail || mount == .action else { throw CancellationError() }
        guard budget.isFinite,budget > 0,!UserDefaults.standard.bool(forKey:"privateMode"),
              BpxLocalTrackStore.enabled.contains(where:{ $0.digest == script.digest }) else { throw CancellationError() }
        let revision = BpxLocalTrackStore.revision
        let runner = ScriptRuntime()
        runner.offlineLimit = min(mount.timeout,budget)
        let context:[String:Any]
        if let menu { context = try menu.context(script) }
        else { context = try script.context(input,for:mount) }
        runner.arguments = ["scriptSource":script.source,"entry":entry,
                            "video":callback?.merging(into:context) ?? context,
                            "defaults":try BpxLocalTrackStore.options(for:script)]
        runner.body = #"""
        const prefix = [
          '"use strict";',
          'for (const name of ["fetch","XMLHttpRequest","WebSocket","WebTransport","EventSource","Worker","SharedWorker","importScripts","RTCPeerConnection","BroadcastChannel","indexedDB","caches"]) {',
          '  Object.defineProperty(self,name,{value:undefined,writable:false,configurable:false});',
          '}',
          'Object.defineProperty(self,"BiliPai",{value:Object.freeze({log:()=>{}}),writable:false,configurable:false});'
        ].join("\n");
        const suffix = [
          'self.onmessage = async function(event){',
          '  try {',
          '    const {entry,video,defaults}=event.data, handlers=globalThis.BPX?.handlers;',
          '    if(!handlers || !Object.prototype.hasOwnProperty.call(handlers,entry) || typeof handlers[entry]!=="function") throw Error();',
          '    const result = await handlers[entry](video,defaults);',
          '    if (!result || typeof result!=="object" || Array.isArray(result)) throw Error();',
          '    const text=JSON.stringify(result);',
          '    self.postMessage(text.length<=1048576 ? text : null);',
          '  } catch { self.postMessage(null); }',
          '};'
        ].join("\n");
        const url=URL.createObjectURL(new Blob([prefix,"\n",scriptSource,"\n",suffix],{type:"text/javascript"}));
        let worker;
        try {
          worker=new Worker(url);
          return await new Promise((resolve,reject)=>{
            worker.onerror=()=>reject(Error("Track failure"));
            worker.onmessageerror=()=>reject(Error("Track failure"));
            worker.onmessage=e=>typeof e.data==="string" ? resolve(e.data) : reject(Error("Track failure"));
            worker.postMessage({entry,video,defaults});
          });
        } finally {
          worker?.terminate();
          URL.revokeObjectURL(url);
        }
        """#
        let result = try await runner.runDocument()
        try Task.checkCancellation()
        guard revision == BpxLocalTrackStore.revision,!UserDefaults.standard.bool(forKey:"privateMode")
        else { throw CancellationError() }
        if mount == .detail || mount == .action {
            guard result.valueMap != nil else { throw Failure("详情面板返回格式错误") }
            return result
        }
        if mount == .control {
            guard result.valueMap != nil else { throw Failure("播放事件返回格式错误") }
            return result
        }
        guard let payload = result.valueMap,
              ["markers","subtitles","danmaku"].allSatisfy({ payload[$0] == nil || payload[$0] is [Any] })
        else { throw Failure("播放器轨道返回格式错误") }
        return result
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
