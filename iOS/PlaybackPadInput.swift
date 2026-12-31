// GPL-3.0 · GamepadControlEngine. GameController physical south/east/west/north
// positions are resolved through the active player's profile, never its title.
import Foundation
import GameController

@MainActor final class PlaybackPadInput {
    typealias Frame = PlayerPadPolicy.Frame
    private static weak var current:PlaybackPadInput?
    static var controller:GCController? {
        GCController.current.flatMap { $0.extendedGamepad == nil ? nil : $0 } ??
            GCController.controllers().first { $0.extendedGamepad != nil }
    }
    let name:String
    let device:GCController
    private let profile:GCExtendedGamepad
    private var pulse:Task<Void,Never>?
    let events:AsyncStream<Frame>
    private let sink:AsyncStream<Frame>.Continuation
    var owns:Bool { Self.current === self && Self.controller === device && device.extendedGamepad === profile }
    init?(_ controller:GCController) {
        guard let pad = controller.extendedGamepad else { return nil }
        Self.current?.stop()
        device = controller
        profile = pad
        name = [controller.vendorName ?? "",controller.productCategory].filter { !$0.isEmpty }.joined(separator:" ")
        let (events,sink) = AsyncStream<Frame>.makeStream(bufferingPolicy:.bufferingNewest(32))
        self.events = events
        self.sink = sink
        Self.current = self
        // Frame values are copied at the event, so a quick down/up is not
        // lost between two display refreshes. Idle devices need no timer.
        pad.valueChangedHandler = { @Sendable pad,_ in
            sink.yield(PlaybackPadInput.read(pad))
        }
        sink.yield(Self.read(pad))
    }
    func frames(_ enabled:Bool) {
        if !enabled { pulse?.cancel(); pulse = nil; return }
        guard pulse == nil else { return }
        pulse = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for:.milliseconds(16)) } catch { return }
                guard let self,self.owns,!Task.isCancelled else { return }
                self.sink.yield(Self.read(self.profile))
            }
        }
    }
    func stop() {
        frames(false)
        if Self.current === self { profile.valueChangedHandler = nil; Self.current = nil }
        sink.finish()
    }
    nonisolated private static func read(_ pad:GCExtendedGamepad) -> Frame {
        let buttons:[(PlayerPadConfig.Button,GCControllerButtonInput?)] = [
            (.a,pad.buttonA),(.b,pad.buttonB),(.x,pad.buttonX),(.y,pad.buttonY),
            (.leftShoulder,pad.leftShoulder),(.rightShoulder,pad.rightShoulder),
            (.leftStick,pad.leftThumbstickButton),(.rightStick,pad.rightThumbstickButton),
            (.menu,pad.buttonMenu),(.options,pad.buttonOptions)
        ]
        var frame = Frame()
        for (key,button) in buttons where button?.isPressed == true { frame.buttons.insert(key) }
        frame.left = Double(pad.leftTrigger.value)
        frame.right = Double(pad.rightTrigger.value)
        frame.dx = Double(pad.dpad.xAxis.value)
        frame.dy = Double(pad.dpad.yAxis.value)
        frame.x = Double(pad.rightThumbstick.xAxis.value)
        frame.y = Double(pad.rightThumbstick.yAxis.value)
        return frame
    }
}
