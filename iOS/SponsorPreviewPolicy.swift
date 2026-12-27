// GPL-3.0 · VideoPlaybackViewModel.previewSponsorContribution and VideoPlaybackPolicies.
import Foundation

struct SponsorPreviewPolicy:Identifiable,Equatable {
    let id = UUID()
    let target:SponsorDraftTarget
    let start,lead,end,duration:Int
    init?(_ row:SponsorSegmentDraft,duration:Int,target:SponsorDraftTarget) {
        guard row.actionType == "skip",SponsorBlockContribution.valid(row,durationMs:duration),
              target.cid > 0,!target.bv.isEmpty else { return nil }
        self.target = target
        self.duration = duration
        start = row.startMs
        lead = max(0,start-2000)
        end = min(duration,row.endMs)
    }
    enum Step:Equatable { case wait,jump,timeout }
    func step(position:Int?,pending:Bool,elapsed:TimeInterval) -> Step {
        if !pending,let position,position >= start { return .jump }
        return !elapsed.isFinite || elapsed >= 8 ? .timeout : .wait
    }
}
