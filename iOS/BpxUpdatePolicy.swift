// GPL-3.0 · BpxCompatibility, BpxPolicy, BpxInstaller and BpxInstallAuditSheet.
import Foundation

struct BpxUpdatePolicy:Sendable {
    let added,removed:[String]
    let addedMounts,removedMounts:[String]
    let identical:Bool
    let newer:Bool
    let canInherit:Bool
    let values:[String:String]

    private struct Release {
        let core:[String]
        let pre:[String]
        init?(_ raw:String) {
            let value = raw.trimmingCharacters(in:.whitespacesAndNewlines)
            let pattern = #"^v?([0-9]+)\.([0-9]+)\.([0-9]+)(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?\z"#
            guard let regex = try? NSRegularExpression(pattern:pattern),
                  let match = regex.firstMatch(in:value,range:NSRange(value.startIndex...,in:value)) else { return nil }
            func field(_ n:Int) -> String {
                guard let range = Range(match.range(at:n),in:value) else { return "" }
                return String(value[range])
            }
            core = [field(1),field(2),field(3)]
            pre = field(4).split(separator:".").map(String.init)
        }
        static func numeric(_ a:String,_ b:String) -> Int {
            let left = a.drop(while:{ $0 == "0" }),right = b.drop(while:{ $0 == "0" })
            if left.count != right.count { return left.count < right.count ? -1 : 1 }
            return left == right ? 0 : (left < right ? -1 : 1)
        }
    }
    static func isNewer(_ candidate:String,than installed:String) -> Bool {
        guard let a = Release(candidate),let b = Release(installed) else { return false }
        for (x,y) in zip(a.core,b.core) {
            let result = Release.numeric(x,y)
            if result != 0 { return result > 0 }
        }
        if a.pre.isEmpty || b.pre.isEmpty { return a.pre.isEmpty && !b.pre.isEmpty }
        for (x,y) in zip(a.pre,b.pre) {
            let xn = x.allSatisfy(\.isNumber),yn = y.allSatisfy(\.isNumber)
            if xn != yn { return yn }
            if xn {
                let result = Release.numeric(x,y)
                if result != 0 { return result > 0 }
            } else if x != y { return x > y }
        }
        return a.pre.count > b.pre.count
    }

    private static func permissions(_ script:BpxLocalTrack) -> Set<String> {
        var grants = Set<String>()
        if script.metadata { grants.insert("读取公开视频信息") }
        if script.draftRead { grants.insert("主动操作时读取评论草稿、选区和回复对象") }
        if script.comments {
            if script.actions.contains(where:{ $0.target == .comment }) { grants.insert("读取所选评论") }
            if script.composer != nil && !script.draftRead { grants.insert("读取回复对象昵称") }
        }
        if script.playbackPosition {
            if script.actions.contains(where:{ $0.target == .player }) { grants.insert("菜单读取播放进度") }
            if script.composer != nil { grants.insert("评论按键读取播放进度") }
        }
        if script.panel?.subtitles == true { grants.insert("读取公开视频字幕") }
        if script.clipboardWrite { grants.insert("请求复制文本") }
        if script.openExternalLink { grants.insert("请求打开外部链接") }
        if script.storage { grants.insert("本机扩展存储") }
        for event in script.lifecycleEvents { grants.insert("扩展事件 " + event) }
        for host in script.imageDomains { grants.insert("图片主机 " + host) }
        for host in script.httpDomains { grants.insert("详情脚本 HTTPS GET · " + host) }
        if let subscription = script.subscription {
            if subscription.position { grants.insert("事件读取进度、倍速与播放状态") }
            if subscription.canControl { grants.insert("控制播放") }
            for event in BpxControl.Event.allCases where subscription.accepts(event) {
                grants.insert("播放事件 " + event.rawValue)
            }
        }
        return grants
    }
    private static func mounts(_ script:BpxLocalTrack) -> Set<String> {
        var names = Set<String>()
        if script.trackEntry != nil { names.insert("播放轨道") }
        if script.controlEntry != nil { names.insert("播放控制与事件") }
        if script.panel != nil { names.insert("视频详情面板") }
        if script.composer != nil { names.insert("评论输入扩展") }
        for action in script.actions { names.insert("菜单 · " + action.target.title) }
        return names
    }
    init?(previous:BpxLocalTrack,incoming:BpxLocalTrack,saved:[String:String]) {
        guard previous.id == incoming.id else { return nil }
        let old = Self.permissions(previous),new = Self.permissions(incoming)
        let before = Self.mounts(previous),after = Self.mounts(incoming)
        added = new.subtracting(old).sorted()
        removed = old.subtracting(new).sorted()
        addedMounts = after.subtracting(before).sorted()
        removedMounts = before.subtracting(after).sorted()
        identical = previous.digest == incoming.digest
        newer = Self.isNewer(incoming.version,than:previous.version)
        // Local files have no verified publisher signature. A matching ID,
        // name or author string is never proof of publisher continuity.
        canInherit = identical && old == new && after.isSubset(of:before)
        var inherited:[String:String] = [:]
        if canInherit {
            let types = Dictionary(uniqueKeysWithValues:previous.form.fields.filter(\.editable).map { ($0.key,$0.type) })
            for field in incoming.form.fields where field.editable && types[field.key] == field.type {
                inherited[field.key] = saved[field.key]
            }
        }
        values = incoming.form.resolved(inherited)
    }
}
