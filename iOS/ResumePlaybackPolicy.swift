// GPL-3.0 · ResumePlaybackPolicy: suggest another part that was watched before.
import Foundation

struct ResumeSuggestion: Equatable, Sendable {
    var bvid: String
    var cid: Int
    var label: String
    var positionMs: Int
}

struct ResumeSource: Equatable, Sendable {
    var bvid: String
    var cid: Int
    var label: String
}

enum ResumePlayback {
    // resolveResumePlaybackSuggestion: 15 s minimum progress, 8 s minimum gain.
    static func suggestion(requestCid: Int, firstCid: Int, currentBvid: String, currentCid: Int,
                           sources: [ResumeSource], progress: (String, Int) -> Int,
                           minResumeMs: Int = 15_000, minDeltaMs: Int = 8_000) -> ResumeSuggestion? {
        if requestCid > 0 && requestCid != firstCid { return nil }
        let currentPosition = currentBvid.isEmpty || currentCid <= 0 ? 0 : max(0, progress(currentBvid, currentCid))

        var ordered: [ResumeSource] = []
        var seen = Set<String>()
        for source in sources where source.cid > 0 {
            let key = source.bvid + "#" + String(source.cid)
            if seen.insert(key).inserted { ordered.append(source) }
        }
        let currentIndex = ordered.firstIndex { $0.bvid == currentBvid && $0.cid == currentCid } ?? -1

        var candidates: [(order: Int, suggestion: ResumeSuggestion)] = []
        for (index, source) in ordered.enumerated() {
            if source.bvid == currentBvid && source.cid == currentCid { continue }
            let position = max(0, progress(source.bvid, source.cid))
            if position < minResumeMs { continue }
            candidates.append((index, ResumeSuggestion(bvid: source.bvid, cid: source.cid,
                                                       label: source.label, positionMs: position)))
        }

        // A part after the current one wins over an earlier one; ties keep the first.
        var best: (score: Int, suggestion: ResumeSuggestion)?
        for candidate in candidates {
            let forward = currentIndex >= 0 && candidate.order > currentIndex
            let score = forward ? candidate.order + ordered.count : candidate.order
            if let current = best {
                if score > current.score { best = (score, candidate.suggestion) }
            } else {
                best = (score, candidate.suggestion)
            }
        }
        guard let suggestion = best?.suggestion else { return nil }

        // Staying on the same place gains nothing.
        if suggestion.positionMs > currentPosition, suggestion.positionMs <= currentPosition + minDeltaMs {
            return nil
        }
        return suggestion
    }

    static func promptKey(_ suggestion: ResumeSuggestion) -> String {
        suggestion.bvid + "#" + String(suggestion.cid)
    }

    // shouldShowResumePlaybackPrompt: each target is offered once.
    static func shouldPrompt(_ suggestion: ResumeSuggestion?, enabled: Bool, prompted: (String) -> Bool) -> Bool {
        guard enabled, let suggestion else { return false }
        return !prompted(promptKey(suggestion))
    }

    // A collection row becomes "第N集 标题", the same shape the upstream prompt shows.
    static func seasonLabel(number: String, title: String) -> String {
        let digits = number.prefix { $0.isNumber }
        let name = digits.isEmpty ? number : "第" + digits + "集"
        let trimmed = title.trimmed
        return trimmed.isEmpty ? name : name + " " + trimmed
    }
}

// ResumePromptStore keeps the offered targets so a restart does not ask again.
enum ResumePromptStore {
    static let key = "resumePrompted"
    static let limit = 200

    static func prompted(_ value: String, defaults: UserDefaults = .standard) -> Bool {
        (defaults.stringArray(forKey: key) ?? []).contains(value)
    }

    static func remember(_ value: String, defaults: UserDefaults = .standard) {
        var rows = defaults.stringArray(forKey: key) ?? []
        if rows.contains(value) { return }
        rows.append(value)
        if rows.count > limit { rows = Array(rows.suffix(limit)) }
        defaults.set(rows, forKey: key)
    }

    static func clear(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
    }
}
