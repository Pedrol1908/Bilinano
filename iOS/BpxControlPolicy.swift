// GPL-3.0 · BpxPlayerControlPolicy and BpxPlayerControlHost
import Foundation

enum BpxControl {
    enum Event:String,CaseIterable,Sendable {
        case started = "player.started",position = "player.position",paused = "player.paused"
        case ended = "player.ended",rateChanged = "player.rateChanged"
    }
    struct Events {
        private var active = false
        private var ended = false
        private var lastRate:Float?
        private var lastPosition:Double?
        mutating func sample(playing:Bool,finished:Bool,rate:Float,now:Double) -> [Event] {
            guard now.isFinite,rate.isFinite else { return [] }
            var values = [Event]()
            if finished {
                if !ended { values.append(.ended) }
                ended = true
                active = false
                lastPosition = nil
                return values
            }
            if playing && !active {
                values.append(.started)
                lastPosition = now
                ended = false
            } else if !playing && active {
                values.append(.paused)
                lastPosition = nil
            }
            if let lastRate,lastRate != rate { values.append(.rateChanged) }
            if playing,let prior = lastPosition,now-prior >= 5 {
                values.append(.position)
                lastPosition = now
            }
            active = playing
            lastRate = rate
            return values
        }
    }
    enum Operation:Equatable,Sendable {
        case seek(Double),setRate(Float),pause,toast
    }
    struct Action:Equatable,Sendable {
        let operation:Operation
        let message:String
        init?(_ response:Wire,canControl:Bool,duration:Double) {
            guard let fields = response.valueMap,let name = fields["action"] as? String else { return nil }
            func number(_ key:String) -> Double? {
                guard let n = fields[key] as? NSNumber,CFGetTypeID(n) != CFBooleanGetTypeID(),
                      n.doubleValue.isFinite else { return nil }
                return n.doubleValue
            }
            let toast = (fields["toast"] as? String)?.trimmed ?? ""
            let reason = (fields["reason"] as? String)?.trimmed ?? ""
            switch name.trimmed {
            case "toast":
                guard !toast.isEmpty else { return nil }
                operation = .toast
            case "seek":
                guard canControl,let target = number("seekSec"),target >= 0,duration.isFinite,duration > 0 else { return nil }
                operation = .seek(min(duration,target))
            case "setRate":
                guard canControl,let value = number("playbackRate") else { return nil }
                operation = .setRate(Float(min(3,max(0.25,value))))
            case "pause":
                guard canControl else { return nil }
                operation = .pause
            default:return nil
            }
            message = String((toast.isEmpty ? reason : toast).prefix(120))
        }
    }
    struct Cooldown {
        private var last = [String:Double]()
        private var seeks = [String:(target:Double,at:Double)]()
        mutating func allow(_ operation:Operation,by id:String,now:Double) -> Bool {
            guard now.isFinite,!id.isEmpty else { return false }
            if operation == .toast { return true }
            if let previous = last[id],now-previous < 1.5 { return false }
            if case let .seek(target) = operation {
                if let prior = seeks[id],now-prior.at < 3,abs(prior.target-target) < 2 { return false }
                seeks[id] = (target,now)
            }
            last[id] = now
            return true
        }
    }
    struct Study:Equatable {
        static let key = "bpxStudy",skipKey = "bpxStudyIntro",rateKey = "bpxStudyRate"
        static let id = "official.demo.smart_player"
        let seconds:Int
        let speed:Double
        init?(_ prefs:UserDefaults) {
            guard prefs.bool(forKey:Self.key) else { return nil }
            seconds = min(120,max(0,prefs.integer(forKey:Self.skipKey)))
            let raw = prefs.object(forKey:Self.rateKey) as? Double ?? 1
            speed = raw.isFinite ? min(2.5,max(0.5,raw)) : 1
        }
        // Do not launch an isolated document when the upstream handler
        // cannot return an action for this event.
        func handles(_ event:Event,position:Double,rate:Float) -> Bool {
            switch event {
            case .started:return speed != 1 && abs(Double(rate)-speed) > 0.05
            case .position:return position > 0 && position < Double(seconds)
            default:return false
            }
        }
        var options:[String:Any] { ["skip_intro_sec":seconds,"study_rate":speed] }
    }
}
