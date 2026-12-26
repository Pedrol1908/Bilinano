// GPL-3.0 · BluetoothAvSyncCalibratorDialog.kt, BluetoothAudioExperiencePolicy.kt
import Foundation

enum BluetoothCalibratorPolicy {
    static let period = 800
    static let rate = 44_100
    static let samples = rate * 28 / 1000
    enum Action:Equatable { case light,click,dark }
    struct Event:Equatable {
        let at:Int
        let action:Action
        init(_ at:Int,_ action:Action) { self.at = at; self.action = action }
    }

    // Sample the slider just once per beat. UIKit keeps the video clock as
    // master, so a negative value makes the sound lead the flash.
    static func beat(_ value:Int) -> [Event] {
        let offset = SoundCalibration.normalize(value)
        let light = max(0,-offset),click = max(0,offset)
        let on = Event(light,.light),off = Event(light+70,.dark),tone = Event(click,.click)
        if offset < 0 { return [tone,on,off] }
        return click < off.at ? [on,tone,off] : [on,off,tone]
    }

    // Single-channel PCM16. Wrap the same Hann-windowed pulse in a small
    // in-memory WAV for AVAudioPlayer, with no file or audio-session changes.
    static func pulse() -> Data {
        var data = Data(capacity:44+samples*2)
        func literal(_ value:String) { data.append(contentsOf:value.utf8) }
        func word(_ value:Int) {
            data.append(UInt8(truncatingIfNeeded:value))
            data.append(UInt8(truncatingIfNeeded:value >> 8))
        }
        func dword(_ value:Int) { word(value); word(value >> 16) }
        literal("RIFF"); dword(36+samples*2); literal("WAVEfmt "); dword(16)
        word(1); word(1); dword(rate); dword(rate*2); word(2); word(16)
        literal("data"); dword(samples*2)
        for index in 0..<samples {
            let phase = 2.0 * Double.pi * Double(index)
            let window = 0.5 * (1.0-cos(phase/Double(samples-1)))
            let tone = sin(phase*1000.0/Double(rate))
            word(Int(tone * window * Double(Int16.max) * 0.45))
        }
        return data
    }

    // Transient only. A route may change before its notification reaches
    // Transport. Conversely, A -> B -> A must invalidate A's old dialog.
    struct Output:Equatable {
        let revision:UUID
        let kind,uid:String
        func accepts(_ current:Self?) -> Bool {
            guard let current,!uid.isEmpty,!kind.isEmpty else { return false }
            return self == current
        }
    }
}
