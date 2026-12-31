// GPL-3.0 · ExternalMediaPlayerScreen lifecycle, explicit PiP and temporary boost.
import Foundation

struct ExternalPlaybackPolicy:Equatable {
    // ExternalMediaPlayerScreen uses separate clocks. A play/pause or a
    // different episode starts a fresh interval for saving local progress.
    static let progressInterval = 8
    static let controlsDelayMS = 3_500
    func progressVisit(_ visit:UUID,playing:Bool,live:Bool,remember:Bool,privateMode:Bool) -> UUID? {
        playing && !live && remember && !privateMode && !suspended ? visit : nil
    }
    struct Expansion {
        private(set) var request:UUID?
        mutating func enter(phone:Bool,portrait:Bool,active:Bool,inline:Bool) -> UUID? {
            guard phone,portrait,active,inline,request == nil else { return nil }
            let id = UUID()
            request = id
            return id
        }
        mutating func rejected(_ id:UUID) {
            if request == id { request = nil }
        }
        mutating func leave(sameWindow:Bool,active:Bool) -> Bool {
            defer { request = nil }
            return request != nil && sameWindow && active
        }
    }
    enum Picture:Equatable {
        case inline,preparing,requested,active,restoring
        var keepsAudio:Bool { self == .requested || self == .active || self == .restoring }
        var presented:Bool { self == .active || self == .restoring }
    }
    private(set) var picture = Picture.inline
    private(set) var request:UUID?
    var background = false
    var sceneHidden = false
    var appHidden = false
    var interrupted = false
    var hidden:Bool { sceneHidden || appHidden }
    var keepsAudio:Bool { background || picture.keepsAudio }
    var suspended:Bool { interrupted || (hidden && !keepsAudio) }

    mutating func begin() -> UUID? {
        guard !hidden,!interrupted,request == nil,picture == .inline else { return nil }
        let token = UUID()
        request = token
        picture = .preparing
        return token
    }
    mutating func submit(_ token:UUID) -> Bool {
        guard request == token,picture == .preparing,!hidden,!interrupted else { return false }
        picture = .requested
        return true
    }
    mutating func started(_ token:UUID) -> Bool {
        guard request == token,picture == .requested else { return false }
        picture = .active
        return true
    }
    mutating func restoring(_ token:UUID) -> Bool {
        guard request == token,picture.presented else { return false }
        picture = .restoring
        return true
    }
    // A swipe back to the app is different from pressing the X in PiP.
    // On failure, keep the intent in the original page unchanged.
    enum Exit:Equatable { case stale,failed,closed,returned }
    mutating func finish(_ token:UUID) -> Exit {
        guard request == token else { return .stale }
        let result:Exit = picture == .restoring ? .returned : (picture == .active ? .closed : .failed)
        request = nil
        picture = .inline
        return result
    }

    struct Boost {
        private(set) var ticket:UUID?
        private(set) var temporary:Float?
        mutating func begin(_ value:Float) -> UUID? {
            guard ticket == nil,value.isFinite,(0.5...3).contains(value) else { return nil }
            let id = UUID()
            temporary = value
            ticket = id
            return id
        }
        mutating func finish(_ id:UUID) -> Bool {
            guard id == ticket else { return false }
            self = Boost()
            return true
        }
    }
    struct Scrub:Equatable {
        let visit:UUID
        let duration:Double
        let width:Double
        func target(x:Double,visit:UUID,duration:Double,width:Double) -> Double? {
            guard self.visit == visit,duration.isFinite,duration > 0,duration <= Double(Int32.max),
                  abs(self.duration-duration) < 0.001,width.isFinite,width >= 24,
                  abs(self.width-width) < 0.5,x.isFinite else { return nil }
            return duration * min(1,max(0,x/width))
        }
    }
    static func buffered(position:Double,ranges:[ClosedRange<Double>],duration:Double) -> Double {
        guard duration.isFinite,duration > 0,position.isFinite,position >= 0 else { return 0 }
        var end = min(position,duration)
        for range in ranges.sorted(by:{ $0.lowerBound < $1.lowerBound }) {
            guard range.lowerBound.isFinite,range.upperBound.isFinite,range.lowerBound >= 0 else { continue }
            if range.lowerBound > end + 0.05 { break }
            end = min(duration,max(end,range.upperBound))
        }
        return end
    }
}
