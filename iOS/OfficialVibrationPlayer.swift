// GPL-3.0 · BiliPai OfficialVibrationTrackPlayer, AnimationSettingsScreen.
// The media clock owns the timeline. No network or engine starts without a track.
import SwiftUI
import CoreHaptics

struct OfficialVibrationSettings:View {
    @AppStorage(OfficialVibration.master) private var master = true
    @AppStorage(OfficialVibration.enabled) private var enabled = true
    var body:some View {
        if CHHapticEngine.capabilitiesForHardware().supportsHaptics {
            Toggle("触觉反馈",isOn:$master)
            Toggle("视频官方振动轨",isOn:$enabled)
                .disabled(!master)
                .accessibilityHint("在支持的视频中跟随播放进度振动，暂停或进入后台时停止")
        }
    }
}

private enum VibrationDownload {
    private final class Redirect:NSObject,URLSessionTaskDelegate {
        func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                        newRequest request:URLRequest,completionHandler:@escaping (URLRequest?) -> Void) {
            guard let url = request.url,OfficialVibration.Source.file(url.absoluteString) == url else {
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }
    }
    static func read(_ url:URL) async throws -> [OfficialVibration.Event] {
        guard OfficialVibration.Source.file(url.absoluteString) == url else { return [] }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration:config,delegate:Redirect(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        let (bytes,response) = try await session.bytes(for:URLRequest(url:url))
        guard let http = response as? HTTPURLResponse,http.statusCode == 200,
              let final = http.url,OfficialVibration.Source.file(final.absoluteString) == final,
              http.expectedContentLength <= Int64(OfficialVibration.limit) else { return [] }
        var data = Data()
        for try await byte in bytes {
            guard data.count < OfficialVibration.limit else { return [] }
            if data.count % 8192 == 0 { try Task.checkCancellation() }
            data.append(byte)
        }
        try Task.checkCancellation()
        return OfficialVibration.timeline(data)
    }
}

@MainActor private final class VibrationOutput {
    private var engine:CHHapticEngine?
    private var player:CHHapticPatternPlayer?

    private func pattern(_ event:OfficialVibration.Event,curve:Bool) throws -> CHHapticPattern {
        let points = curve ? event.envelope() : []
        let continuous = event.duration > 0
        let params = [
            CHHapticEventParameter(parameterID:.hapticIntensity,value:points.isEmpty ? event.intensity : 1),
            CHHapticEventParameter(parameterID:.hapticSharpness,value:points.isEmpty ? event.sharpness : 0.5)
        ]
        let pulse = CHHapticEvent(eventType:continuous ? .hapticContinuous : .hapticTransient,
                                  parameters:params,relativeTime:0,duration:Double(event.duration)/1000)
        guard !points.isEmpty else { return try CHHapticPattern(events:[pulse],parameters:[]) }
        // Haptic intensity control multiplies, sharpness control adds.
        let strength = CHHapticParameterCurve(parameterID:.hapticIntensityControl,controlPoints:points.map {
            CHHapticParameterCurve.ControlPoint(relativeTime:Double($0.ms)/1000,value:$0.intensity)
        },relativeTime:0)
        let sharpness = CHHapticParameterCurve(parameterID:.hapticSharpnessControl,controlPoints:points.map {
            CHHapticParameterCurve.ControlPoint(relativeTime:Double($0.ms)/1000,value:$0.sharpness-0.5)
        },relativeTime:0)
        return try CHHapticPattern(events:[pulse],parameterCurves:[strength,sharpness])
    }

    func stop() {
        try? player?.stop(atTime:CHHapticTimeImmediate)
        player = nil
    }
    func close() {
        stop()
        engine?.stop(completionHandler:nil)
        engine = nil
    }
    func play(_ event:OfficialVibration.Event) -> Bool {
        do {
            if engine == nil {
                let haptics = try CHHapticEngine()
                haptics.playsHapticsOnly = true
                haptics.isAutoShutdownEnabled = true
                engine = haptics
            }
            guard let engine else { return false }
            try engine.start()
            let next:CHHapticPatternPlayer
            do { next = try engine.makePlayer(with:pattern(event,curve:true)) }
            catch { next = try engine.makePlayer(with:pattern(event,curve:false)) }
            stop()
            try next.start(atTime:CHHapticTimeImmediate)
            player = next
            return true
        } catch {
            // Audio and video must continue even if a device loses haptics.
            close()
            return false
        }
    }
}

@MainActor final class OfficialVibrationPlayer {
    typealias Source = OfficialVibration.Source
    typealias Event = OfficialVibration.Event
    private var output:VibrationOutput?
    private var task:Task<Void,Never>?
    private var cursor:OfficialVibration.Cursor?
    private var announced = false
    private var emitted = false
    private(set) var source:Source?
    private lazy var supported = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    #if DEBUG && targetEnvironment(simulator)
    var fixture:((URL) async -> [Event])?
    var record:((Event?) -> Void)?
    #endif

    deinit { task?.cancel() }

    func pause() {
        guard emitted else { return }
        emitted = false
        output?.stop()
        #if DEBUG && targetEnvironment(simulator)
        record?(nil)
        #endif
    }
    func seek(to ms:Int) {
        pause()
        cursor?.seek(to:ms)
    }
    func clear() {
        task?.cancel()
        task = nil
        pause()
        output?.close()
        output = nil
        cursor = nil
        source = nil
        announced = false
    }

    func load(_ target:Source,position:@escaping @MainActor () -> Int?,notify:@escaping @MainActor () -> Void) {
        guard source != target else { return }
        let previouslyAnnounced = announced && source?.bv == target.bv && source?.cid == target.cid
        clear()
        #if DEBUG && targetEnvironment(simulator)
        guard supported || fixture != nil else { return }
        #else
        guard supported else { return }
        #endif
        source = target
        announced = previouslyAnnounced
        task = Task { [weak self] in
            let events:[Event]
            do {
                #if DEBUG && targetEnvironment(simulator)
                if let fixture = self?.fixture { events = await fixture(target.url) }
                else { events = try await VibrationDownload.read(target.url) }
                #else
                events = try await VibrationDownload.read(target.url)
                #endif
            } catch { return }
            guard !Task.isCancelled,self?.source == target,!events.isEmpty else { return }
            self?.cursor = OfficialVibration.Cursor(events)
            while !Task.isCancelled,self?.source == target {
                let current = position()
                if let current {
                    self?.poll(current,notify:notify)
                } else {
                    self?.pause()
                }
                try? await Task.sleep(for:.milliseconds(current == nil ? 180 : 28))
            }
        }
    }

    private func poll(_ ms:Int,notify:() -> Void) {
        guard let event = cursor?.poll(ms,playing:true) else { return }
        #if DEBUG && targetEnvironment(simulator)
        if let record {
            record(event)
            emitted = true
            if !announced { announced = true; notify() }
            return
        }
        #endif
        if output == nil { output = VibrationOutput() }
        emitted = output?.play(event) == true
        if emitted,!announced { announced = true; notify() }
    }
}
