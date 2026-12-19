// GPL-3.0 · CI-only alternate rendition of BiliPai's player_speed_video.mp4.
// macOS AVFoundation scales the pinned sample. Nothing is bundled with the app.
import Foundation
import AVFoundation
import CoreGraphics
import Darwin

@main struct Rendition {
    static func main() async {
        do {
            do {
                try await render()
            } catch let error as NSError where error.domain == AVFoundationErrorDomain &&
                error.code == AVError.Code.decodeFailed.rawValue {
                // The macOS runner can lose its decoder while exporting. Keep
                // this error visible and retry only the export, never the app.
                print("::warning::Host decoder failed during fixture generation \(error). Reopening pinned video once.")
                try await Task.sleep(for:.seconds(2))
                try await render()
            }
        } catch {
            print("::error::Video rendition generation failed \(error as NSError)")
            exit(1)
        }
    }
    private static func render() async throws {
        let source = URL(fileURLWithPath:"Android/app/src/debug/assets/player_speed_video.mp4")
        let target = URL(fileURLWithPath:"build/player_speed_scaled.mp4")
        let input = AVURLAsset(url:source)
        guard let track = try await input.loadTracks(withMediaType:.video).first else { throw Check.video }
        let size = try await track.load(.naturalSize)
        guard size == CGSize(width:160,height:90) else { throw Check.input }
        let time = try await input.load(.duration)
        guard abs(time.seconds - 30) < 0.2 else { throw Check.input }
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack:track)
        layer.setTransform(CGAffineTransform(scaleX:2,y:2),at:.zero)
        let step = AVMutableVideoCompositionInstruction()
        step.timeRange = CMTimeRange(start:.zero,duration:time)
        step.layerInstructions = [layer]
        let composition = AVMutableVideoComposition()
        composition.instructions = [step]
        composition.renderSize = CGSize(width:320,height:180)
        composition.frameDuration = CMTime(value:1,timescale:24)
        guard let export = AVAssetExportSession(asset:input,presetName:AVAssetExportPresetHighestQuality) else {
            throw Check.export
        }
        export.videoComposition = composition
        export.shouldOptimizeForNetworkUse = true
        if FileManager.default.fileExists(atPath:target.path) { try FileManager.default.removeItem(at:target) }
        try await export.export(to:target,as:.mp4)
        let result = AVURLAsset(url:target)
        guard let encoded = try await result.loadTracks(withMediaType:.video).first,
              try await encoded.load(.naturalSize) == composition.renderSize,
              abs(try await result.load(.duration).seconds - time.seconds) < 0.2 else { throw Check.output }
        print("Pinned BiliPai video scaled from 160x90 to 320x180")
    }
    enum Check:Error { case video,input,export,output }
}
