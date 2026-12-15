// GPL-3.0 · VideoshotData, PlayerControlsAutoHide and PortraitPlayerCollapseMode
import Foundation

struct PlayerShots: Sendable {
    struct Frame: Hashable, Sendable {
        let url: URL
        let x, y, width, height: Int
        let columns, rows: Int
    }
    let columns, rows, width, height: Int
    let images: [String]
    let timeline: [Double]
    let duration: Double

    init?(_ data: Wire, duration: Double) {
        guard duration.isFinite, duration > 0 else { return nil }
        self.duration = duration
        let row = data.payload
        columns = row["img_x_len"].exists ? row["img_x_len"].int : 10
        rows = row["img_y_len"].exists ? row["img_y_len"].int : 10
        width = row["img_x_size"].exists ? row["img_x_size"].int : 160
        height = row["img_y_size"].exists ? row["img_y_size"].int : 90
        images = row["image"].list.map(\.text)
        guard (1...100).contains(columns), (1...100).contains(rows),
              (1...2048).contains(width), (1...2048).contains(height),
              columns * width <= 8192, rows * height <= 8192,
              !images.isEmpty, images.count <= 4096 else { return nil }
        let raw = row["index"].list.map { max(0, $0.real) }
        guard raw.count <= 500_000, raw.allSatisfy(\.isFinite),
              zip(raw, raw.dropFirst()).allSatisfy({ $0.0 <= $0.1 }) else { return nil }
        // Android accepts milliseconds or seconds, using the last sample as the hint.
        let last = raw.last ?? 0
        let seconds = last > 0 && last < floor(duration * 1000 / 2)
        timeline = seconds ? raw : raw.map { $0 / 1000 }
    }

    func frame(at time: Double) -> Frame? {
        guard time.isFinite else { return nil }
        let perImage = columns * rows
        let last = images.count * perImage - 1
        var index: Int
        if timeline.isEmpty {
            index = Int((min(1, max(0, time / duration)) * Double(last)).rounded())
        } else {
            var lo = 0, hi = timeline.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if timeline[mid] <= time { lo = mid + 1 } else { hi = mid }
            }
            index = min(last, max(0, lo - 1))
        }
        guard let url = images[index / perImage].secureURL, let host = url.host?.lowercased(),
              ["hdslb.com","biliimg.com","bilivideo.com","bilibili.com"].contains(where:{
                  host == $0 || host.hasSuffix("." + $0)
              }) else { return nil }
        let offset = index % perImage
        return Frame(url:url, x:(offset % columns) * width, y:(offset / columns) * height,
                     width:width, height:height, columns:columns, rows:rows)
    }
}

enum PlayerSurfacePolicy {
    static func hideDelay(_ selection: Int, playing: Bool, accessible: Bool, active: Bool) -> Int? {
        guard active, playing, !accessible, selection != -1 else { return nil }
        return [8,15,30].contains(selection) ? selection : 4
    }
    enum Rule: Int, CaseIterable {
        case off, paused, always
        var title: String { ["关闭","仅暂停时","始终允许"][rawValue] }
    }
    static let modes: [(Rule,Rule)] = [(.off,.off),(.always,.off),(.off,.always),(.always,.always),
        (.paused,.paused),(.paused,.off),(.off,.paused),(.always,.paused),(.paused,.always)]
    static func rule(_ code: Int, tall: Bool) -> Rule {
        let pair = modes[modes.indices.contains(code) ? code : 0]
        return tall ? pair.0 : pair.1
    }
    static func changing(_ code:Int, tall: Bool, to rule: Rule) -> Int {
        let other = self.rule(code,tall:!tall)
        return modes.firstIndex { tall ? $0.0 == rule && $0.1 == other : $0.1 == rule && $0.0 == other } ?? 0
    }
    static func allowCollapse(_ code:Int, tall:Bool, paused:Bool) -> Bool {
        switch rule(code,tall:tall) {
        case .off: return false
        case .paused: return paused
        case .always: return true
        }
    }
    static func position(x:Double, width:Double, duration:Double) -> Double? {
        guard x.isFinite, width.isFinite, width > 0, duration.isFinite, duration > 0 else { return nil }
        return min(1,max(0,x / width)) * duration
    }
}
