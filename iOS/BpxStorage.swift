// GPL-3.0 · BpxSandboxRuntime account storage, BpxInstaller storageNamespace
import Foundation

@MainActor enum BpxStorage {
    private typealias Policy = BpxStoragePolicy
    // No session state or login nonce is saved in this file.
    private struct Page:Codable {
        let partition:Policy.Partition
        let generation:UUID
        let entries:[String:String]
    }
    final class Session {
        fileprivate let owner:BpxStoragePolicy.Owner
        fileprivate var used = false
        let seed:[[String]]
        fileprivate init(_ owner:BpxStoragePolicy.Owner,_ entries:[String:String]) {
            self.owner = owner
            seed = entries.map { [$0.key,$0.value] }
        }
    }

    private static var grants:[UUID:UUID] = [:]
    private static func directory(_ installation:UUID) -> URL {
        LibraryFiles.folder.appendingPathComponent("BPXStorage",isDirectory:true)
            .appendingPathComponent(installation.uuidString,isDirectory:true)
    }
    private static func file(_ partition:Policy.Partition) throws -> URL {
        // The host computes the digest from the source and its storage scope.
        // An extension identifier or JS storage key is never a path component.
        guard partition.primary >= 0,partition.digest.utf8.count == 64,
              partition.digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { throw Failure("无法确认扩展存储分区。") }
        return directory(partition.installation)
            .appendingPathComponent("v1-\(partition.primary)-\(partition.digest).plist")
    }
    private static func read(_ partition:Policy.Partition) throws -> Page? {
        let url = try file(partition)
        do {
            let attributes = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
            guard attributes.isRegularFile == true,attributes.isSymbolicLink != true,
                  let size = attributes.fileSize,size > 0,size <= 17 * 1024 * 1024 else {
                throw Failure("扩展存储格式异常。")
            }
            let data = try Data(contentsOf:url,options:.mappedIfSafe)
            let page = try PropertyListDecoder().decode(Page.self,from:data)
            guard page.partition == partition else { throw CancellationError() }
            try Policy.validate(page.entries)
            return page
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        } catch {
            // Locked, inaccessible and corrupted pages must not become an empty store.
            throw Failure("无法读取扩展存储，请解锁设备后重试。")
        }
    }
    private static func store(_ page:Page) throws {
        let url = try file(page.partition)
        var folder = directory(page.partition.installation)
        do {
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            var options = URLResourceValues()
            options.isExcludedFromBackup = true
            try folder.setResourceValues(options)
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            let data = try encoder.encode(page)
            try Task.checkCancellation()
            try data.write(to:url,options:[.atomic,.completeFileProtection])
        } catch is CancellationError { throw CancellationError() }
        catch { throw Failure("无法保存扩展数据，请检查设备锁定状态与剩余空间。") }
    }

    private static func access(scope:HistoryScope,installation:UUID,script:BpxLocalTrack,
                               revision:String,permitted:Bool) throws -> (Policy.Owner,Page?) {
        try Task.checkCancellation()
        guard permitted,!UserDefaults.standard.bool(forKey:"privateMode"),
              BpxLocalTrackStore.revision == revision,
              BpxLocalTrackStore.enabled.contains(where:{ $0.id == script.id && $0.digest == script.digest })
        else { throw CancellationError() }
        let grant = grants[installation] ?? UUID()
        grants[installation] = grant
        let partition = Policy.Partition(primary:scope.primary,installation:installation,
                                         scriptID:script.id,digest:script.digest)
        let page = try read(partition)
        let owner = Policy.Owner(partition:partition,scope:scope,revision:revision,grant:grant,
                                 generation:page?.generation)
        return (owner,page)
    }

    static func open(scope:HistoryScope,installation:UUID,script:BpxLocalTrack,
                     revision:String,permitted:Bool) throws -> Session {
        let (owner,page) = try access(scope:scope,installation:installation,script:script,
                                      revision:revision,permitted:permitted)
        return Session(owner,page?.entries ?? [:])
    }

    private static func iptvAccess(scope:HistoryScope,installation:UUID,script:BpxMediaSource,
                                   revision:String,domains:Set<String>) throws -> (Policy.Owner,Policy.IPTV,Page?) {
        try Task.checkCancellation()
        guard script.officialIPTV,!domains.isEmpty,!UserDefaults.standard.bool(forKey:"privateMode"),
              (UserDefaults.standard.string(forKey:BpxMediaStore.revisionKey) ?? "") == revision,
              let row = try BpxMediaStore.installed(scope).first(where:{
                  $0.enabled && $0.scope == scope && $0.installation == installation &&
                  $0.source.officialIPTV && $0.source.provider == script.provider && $0.id == script.id
              }) else { throw CancellationError() }
        for mount in script.mounts {
            guard let plan = try? BpxMediaSessionPolicy.plan(source:script,mount:mount,values:row.values,grants:row.grants),
                  plan.persistent,plan.domains == domains,
                  let cache = Policy.IPTV(scope:scope,installation:installation,scriptID:script.id,
                                          provider:script.provider,domains:domains,settings:plan.settings)
            else { continue }
            let grant = grants[installation] ?? UUID()
            grants[installation] = grant
            let page = try read(cache.partition)
            let owner = Policy.Owner(partition:cache.partition,scope:scope,revision:revision,grant:grant,
                                     generation:page?.generation)
            return (owner,cache,page)
        }
        throw CancellationError()
    }

    static func openIPTV(scope:HistoryScope,installation:UUID,script:BpxMediaSource,
                         revision:String,domains:Set<String>) throws -> Session {
        let (owner,cache,page) = try iptvAccess(scope:scope,installation:installation,script:script,
                                               revision:revision,domains:domains)
        // Expired or incomplete playlists supply an empty seed. Keep the
        // on-disk generation so another reader's refresh cannot be overwritten.
        let seed = page.flatMap { cache.snapshot($0.entries,now:Int64(Date.now.timeIntervalSince1970 * 1000)) }
        return Session(owner,seed ?? [:])
    }

    static func commitIPTV(_ session:Session,changes:Any?,scope:HistoryScope,installation:UUID,
                           script:BpxMediaSource,revision:String,domains:Set<String>) throws {
        guard !session.used else { throw CancellationError() }
        session.used = true
        guard session.owner.scope == scope,session.owner.revision == revision,
              session.owner.partition.installation == installation,grants[installation] == session.owner.grant
        else { throw CancellationError() }
        let (owner,cache,_) = try iptvAccess(scope:scope,installation:installation,script:script,
                                            revision:revision,domains:domains)
        guard session.owner.accepts(owner,permitted:script.officialIPTV) else { throw CancellationError() }
        let seed = Dictionary(uniqueKeysWithValues:session.seed.map { ($0[0],$0[1]) })
        guard let entries = try cache.updated(changes,seed:seed,now:Int64(Date.now.timeIntervalSince1970 * 1000)) else { return }
        try store(Page(partition:owner.partition,generation:UUID(),entries:entries))
    }

    static func result(_ envelope:Wire,session:Session?) throws -> Wire {
        guard let map = envelope.valueMap,map.count == 2,let value = map["value"] as? [String:Any],
              let changes = map["changes"] as? [[String]],changes.count <= 2 * Policy.maxKeys,
              session != nil || changes.isEmpty,session?.used != true else {
            throw Failure("扩展返回了无效的存储请求。")
        }
        let data = try JSONSerialization.data(withJSONObject:value,options:[.withoutEscapingSlashes])
        guard data.count <= Policy.maxResultBytes else { throw Failure("扩展返回内容超过 1 MiB。") }
        return Wire(value)
    }

    // Serialized on the main actor, with no suspension between checking the
    // persisted generation and the atomic replacement. Never retry a handler.
    static func commit(_ session:Session,changes:Any?,scope:HistoryScope,installation:UUID,
                       script:BpxLocalTrack,revision:String,permitted:Bool) throws {
        guard !session.used else { throw CancellationError() }
        session.used = true
        guard installation == session.owner.partition.installation,scope == session.owner.scope,
              revision == session.owner.revision,script.id == session.owner.partition.scriptID,
              script.digest == session.owner.partition.digest,grants[installation] == session.owner.grant
        else { throw CancellationError() }
        let (owner,page) = try access(scope:scope,installation:installation,script:script,
                                      revision:revision,permitted:permitted)
        guard session.owner.accepts(owner,permitted:permitted) else {
            throw Failure("扩展数据已更新，请重新打开面板再试。")
        }
        let next = try Policy.applying(changes,to:page?.entries ?? [:])
        guard let rows = changes as? [[String]],!rows.isEmpty else { return }
        // Clearing writes a fresh generation as well. Otherwise a pending first
        // write from a previously empty namespace could succeed after a clear.
        try store(Page(partition:owner.partition,generation:UUID(),entries:next))
    }

    static func revoke(installation:UUID,erase:Bool) throws {
        // Invalidate before touching disk, even if removal fails.
        grants.removeValue(forKey:installation)
        guard erase else { return }
        do { try FileManager.default.removeItem(at:directory(installation)) }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile { return }
        catch { throw Failure("未能清除本次安装的扩展存储。") }
    }

    // Append after the host's network and browser API denials. The package is
    // the argument of the closure, never in the lexical scope of the snapshot.
    // Native objects, storage paths and grant IDs never enter the worker.
    static let workerPrefix = #"""
    (function (runPackage) {
      "use strict";
      const post = self.postMessage.bind(self);
      const stringify = JSON.stringify;
      const keys = Object.keys, create = Object.create;
      const has = Function.prototype.call.bind(Object.prototype.hasOwnProperty);
      const encode = TextEncoder.prototype.encode.bind(new TextEncoder());
      const binary = self.btoa.bind(self), chars = String.fromCharCode;
      const limit = \#(BpxStoragePolicy.maxValueBytes);
      const capacity = \#(BpxStoragePolicy.maxKeys);
      const stringifyInput = value => value == null ? "" : String(value);
      let active = false, values = create(null);
      const original = create(null);
      function authorize() {
        if (!active) throw Error("Storage unavailable");
      }
      function key(raw) {
        authorize();
        const input = stringifyInput(raw);
        if (!input.trim()) return null;
        const safe = input.replace(/[^A-Za-z0-9_.-]/gu,"_").slice(0,\#(BpxStoragePolicy.maxKeyLength));
        if (safe === "." || safe === "..") throw Error("Invalid storage key");
        return safe;
      }
      const storage = Object.freeze({
        get: async raw => {
          const k = key(raw);
          return k !== null && has(values,k) ? values[k] : null;
        },
        set: async (raw,input) => {
          const k = key(raw), value = stringifyInput(input);
          if (k === null) throw Error("Invalid storage key");
          if (value.length > limit || encode(value).length > limit) throw Error("Storage value exceeds 64 KiB");
          if (!has(values,k) && keys(values).length >= capacity) throw Error("Storage key limit exceeded");
          values[k] = value;
        },
        remove: async raw => { const k = key(raw); if (k !== null) delete values[k]; },
        clear: async () => { authorize(); values = create(null); }
      });
      function base64(text) {
        const bytes = encode(text);
        let buffer = "";
        for (let i = 0; i < bytes.length; i += 4096) {
          buffer += chars(...bytes.subarray(i,i + 4096));
        }
        return binary(buffer);
      }
      function updates() {
        const rows = [];
        for (const name of keys(original)) {
          if (!has(values,name)) rows.push([name]);
        }
        for (const name of keys(values)) {
          if (original[name] !== values[name]) rows.push([name,base64(values[name])]);
        }
        return rows;
      }
      // Keep the reply port and pending promise inside the host closure.
      // The native bridge independently enforces which mount can use request.
      let executing = false;
      function readHTTP(port,media) {
        const send = port.postMessage.bind(port);
        const Result = Promise;
        let pending = null;
        port.onmessage = event => {
          const call = pending;
          pending = null;
          if (!call) return;
          if (event.data === null) call.reject(Error("BPX GET failed"));
          else call.resolve(event.data);
        };
        function transmit(url,options,isRequest) {
          return new Result((resolve,reject) => {
            if (!executing || pending) throw Error("BPX GET unavailable");
            pending = {resolve,reject};
            try {
              const payload = create(null);
              payload.url = stringifyInput(url);
              payload[isRequest ? "init" : "headers"] = options ?? {};
              const raw = stringify(payload);
              if (raw.length > 8192 || encode(raw).length > 8192) throw Error("BPX GET too large");
              send(raw);
            } catch (error) { pending = null; reject(error); }
          });
        }
        const http = create(null);
        http.get = (url,headers) => transmit(url,headers,false);
        if (media) http.request = (url,init) => transmit(url,init,true);
        return Object.freeze(http);
      }
      Object.defineProperty(self,"postMessage",{value:undefined,writable:false,configurable:false});
      self.addEventListener("message",async event => {
        event.stopImmediatePropagation();
        try {
          const {entry,video,defaults,bpxSeed,lifecycle,mediaGet,iptvCache} = event.data;
          active = Array.isArray(bpxSeed);
          const api = {log:()=>{},storage};
          if (event.ports.length) {
            // Only the exact built-in IPTV package can get both capabilities.
            // With no configured URL its demo uses the seed without a port.
            const media = mediaGet === true;
            if (lifecycle || event.ports.length !== 1 || (active && !(media && iptvCache === true))) {
              throw Error("Invalid port");
            }
            api.http = readHTTP(event.ports[0],media);
          }
          Object.defineProperty(self,"BiliPai",{value:Object.freeze(api),writable:false,configurable:false});
          if (active) {
            for (const row of bpxSeed) original[row[0]] = values[row[0]] = row[1];
          }
          runPackage();
          const handlers = globalThis.BPX?.handlers;
          if (!handlers || !has(handlers,entry) || typeof handlers[entry] !== "function") throw Error();
          executing = true;
          const response = await handlers[entry](video,defaults);
          executing = false;
          const result = lifecycle ? {} : response;
          if (!result || typeof result !== "object" || Array.isArray(result)) throw Error();
          active = false;
          const text = stringify(result);
          if (encode(text).length > \#(BpxStoragePolicy.maxResultBytes)) throw Error();
          const resultText = '{"value":' + text + ',"changes":' + stringify(updates()) + '}';
          post(resultText.length <= \#(BpxStoragePolicy.envelopeLimit) ? resultText : null);
        } catch { executing = false; active = false; post(null); }
      },{once:true});
    })(function () {
    """#
    static let workerSuffix = "\n});\n"
}
