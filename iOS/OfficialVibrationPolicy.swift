// GPL-3.0 · BiliPai OfficialVibrationTrackParser and OfficialVibrationTimelineCursor.
import Foundation
import CoreFoundation

enum OfficialVibration {
    static let limit = 4 * 1024 * 1024
    static let enabled = "officialVibrationTrackEnabled"
    static let master = "hapticFeedbackEnabled"
    static func allowed(_ settings:UserDefaults) -> Bool {
        settings.object(forKey:master) as? Bool != false && settings.object(forKey:enabled) as? Bool != false
    }

    struct Source:Equatable,Sendable {
        let bv:String
        let cid:Int
        let url:URL

        init?(bv:String,cid:Int,primary:URL?,fallback:URL?) {
            guard !bv.trimmed.isEmpty,cid > 0,let url = primary ?? fallback else { return nil }
            self.bv = bv
            self.cid = cid
            self.url = url
        }

        static func file(_ address:String) -> URL? {
            guard let url = address.trimmed.secureURL,url.port == nil || url.port == 443,
                  let host = url.host?.lowercased(),!url.path.isEmpty,
                  ["bilibili.com","hdslb.com","bilivideo.com","bilivideo.cn","biliimg.com"].contains(where:{
                      host == $0 || host.hasSuffix("." + $0)
                  }) else { return nil }
            return url
        }
        static func supplemental(_ data:Wire,bv:String,cid:Int) -> URL? {
            guard (!data["bvid"].exists || data["bvid"].text == bv),
                  (!data["cid"].exists || data["cid"].int == cid) else { return nil }
            return file(data["vibrate_url"].text)
        }
    }

    struct Point:Equatable,Sendable {
        let ms:Int
        let intensity:Float
        let sharpness:Float
    }

    struct Event:Equatable,Sendable {
        let ms:Int
        let duration:Int
        let intensity:Float
        let sharpness:Float
        var curve:[Point] = []

        // Core Haptics accepts up to 16 points in a parameter curve. Use the
        // same samples for intensity and sharpness and reserve the last for release.
        func envelope(maxPoints:Int = 16) -> [Point] {
            guard duration > 0,maxPoints >= 2 else { return [] }
            let end = duration
            var points:[Point] = []
            for point in curve where point.ms < end {
                if point.ms == points.last?.ms { points.removeLast() }
                points.append(point)
            }
            if points.count < 2 {
                points = [Point(ms:0,intensity:intensity,sharpness:sharpness),
                          Point(ms:end-10,intensity:intensity,sharpness:sharpness)]
            } else if points[0].ms > 0 {
                points.insert(Point(ms:0,intensity:0,sharpness:points[0].sharpness),at:0)
            }
            let count = min(16,maxPoints)-1
            if points.count > count {
                if count == 1 {
                    points = [points[0]]
                } else {
                    let scale = Double(points.count-1)/Double(count-1)
                    points = (0..<count).map { points[Int((Double($0)*scale).rounded())] }
                }
            }
            points.append(Point(ms:end,intensity:0,sharpness:points.last?.sharpness ?? sharpness))
            return points
        }
    }

    private static func number(_ row:Wire,_ key:String) -> Double? {
        if let n = row.valueMap?[key] as? NSNumber,CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
        return Double(row[key].text.trimmed)
    }
    private static func finite(_ row:Wire,_ key:String) -> Double? {
        guard let value = number(row,key),value.isFinite else { return nil }
        return value
    }
    private static func unit(_ value:Double,percent:Bool = false) -> Float {
        Float(max(0,min(1,percent && value > 1 ? value/100 : value)))
    }

    private static func richCurve(_ array:Wire) -> [Point] {
        array.list.compactMap { row -> Point? in
            guard let t = finite(row,"Time"),t >= 0,let ms = Int(exactly:t.rounded()),
                  let strength = finite(row,"Intensity") else { return nil }
            let frequency = finite(row,"Frequency") ?? 0.5
            return Point(ms:ms,intensity:unit(strength,percent:true),sharpness:unit(frequency,percent:true))
        }.sorted { $0.ms < $1.ms }
    }

    private static func parse(_ row:Wire,base:Double) -> Event? {
        let kind = row["EventType"].text.trimmed.lowercased()
        let ahap = kind == "haptictransient" || kind == "hapticcontinuous"
        let type = ahap ? kind : row["Type"].text.trimmed.lowercased()
        guard ahap || type == "transient" || type == "continuous" else { return nil }
        let scale:Double = ahap ? 1000 : 1
        let time = number(row,ahap ? "Time" : "RelativeTime") ?? 0
        guard time >= 0,let ms = Int(exactly:(base+time*scale).rounded()) else { return nil }
        let length = (finite(row,ahap ? "EventDuration" : "Duration") ?? (80/scale))*scale
        let duration = type.hasSuffix("continuous") ? Int(min(5000,max(20,length)).rounded()) : 0
        var intensity:Float = 0.7
        var sharpness:Float = 0.5
        var points:[Point] = []
        if ahap {
            for p in row["EventParameters"].list {
                guard let value = finite(p,"ParameterValue") else { continue }
                switch p["ParameterID"].text.lowercased() {
                case "hapticintensity": intensity = unit(value)
                case "hapticsharpness": sharpness = unit(value)
                default:break
                }
            }
        } else {
            let parameters = row["Parameters"]
            points = richCurve(parameters["Curve"])
            intensity = finite(parameters,"Intensity").map { unit($0,percent:true) }
                ?? points.map(\.intensity).max() ?? intensity
            sharpness = finite(parameters,"Frequency").map { unit($0,percent:true) }
                ?? points.map(\.sharpness).max() ?? sharpness
        }
        guard intensity > 0 else { return nil }
        return Event(ms:ms,duration:duration,intensity:intensity,sharpness:sharpness,curve:points)
    }

    static func timeline(_ data:Data) -> [Event] {
        guard !data.isEmpty,data.count <= limit,let root = try? Wire(data:data) else { return [] }
        var events:[Event] = []
        func append(_ array:Wire,at offset:Double) {
            for item in array.list {
                if Task.isCancelled { return }
                let event = item["Event"]
                if let parsed = parse(event.valueMap == nil ? item : event,base:offset) { events.append(parsed) }
            }
        }
        for group in root["PatternList"].list {
            guard !Task.isCancelled else { return [] }
            append(group["Pattern"],at:max(0,finite(group,"AbsoluteTime") ?? 0))
        }
        append(root["Pattern"],at:0)
        // Swift sort is stable. Equal strength at equal timestamps selects the last.
        return Task.isCancelled ? [] : events.sorted { $0.ms < $1.ms }
    }

    struct Cursor {
        private let events:[Event]
        private var last:Int?
        private var next = 0
        init(_ events:[Event]) { self.events = events }

        private func lowerBound(_ ms:Int) -> Int {
            var low = 0
            var high = events.count
            while low < high {
                let mid = (low+high)/2
                if events[mid].ms < ms { low = mid+1 } else { high = mid }
            }
            return low
        }
        mutating func seek(to ms:Int) {
            next = lowerBound(ms)
            last = ms
        }
        mutating func poll(_ ms:Int,playing:Bool) -> Event? {
            guard ms >= 0,playing,!events.isEmpty else { return nil }
            if let last {
                if ms-last < -120 || ms-last > 750 {
                    seek(to:ms)
                    return nil
                }
            } else {
                next = lowerBound(max(0,ms-120))
            }
            last = ms
            var best:Event?
            while next < events.count,events[next].ms <= ms {
                let event = events[next]
                if event.intensity >= (best?.intensity ?? 0) { best = event }
                next += 1
            }
            return best
        }
    }
}
