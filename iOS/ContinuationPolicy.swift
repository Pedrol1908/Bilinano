// GPL-3.0 · 677 continuation policies for recovery, gestures, layout and collapse.
import Foundation
import CoreGraphics
import AVFoundation

// PlayerErrorRecoveryPolicy: local player-operation timeouts are not network I/O.
struct PlayerTimeoutRecovery: Sendable {
    private(set) var retries = 0
    static func isLocalTimeout(_ error: NSError?, status: Int = 0) -> Bool {
        guard let error else { return false }
        var cause: NSError? = error
        var sawNetwork = false
        var local = false
        for _ in 0..<6 {
            guard let current = cause else { break }
            if current.domain == NSURLErrorDomain { sawNetwork = true; break }
            if current.domain == "BiliPaiPlayerTimeout" { local = true; break }
            if current.domain == AVFoundationErrorDomain, current.code == -11800 { local = true }
            let text = ([current.localizedDescription, current.localizedFailureReason ?? "", current.domain] +
                        [current.userInfo[NSLocalizedDescriptionKey] as? String ?? ""]).joined(separator: " ").lowercased()
            if text.contains("detaching surface timed out") || text.contains("setting foreground mode timed out") ||
               text.contains("player release timed out") || text.contains("exotimeoutexception") { local = true }
            cause = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        if sawNetwork { return false }
        _ = status
        return local
    }
    mutating func consume(_ error: NSError?, status: Int = 0) -> Bool {
        guard Self.isLocalTimeout(error, status: status), retries < 1 else { return false }
        retries += 1
        return true
    }
    mutating func reset() { retries = 0 }
}

enum PlaybackHandoff: Equatable, Sendable {
    case keep, stop
    static func onDetailDisappear(fullScreen: Bool, pictureInPicture: Bool, handedOff: Bool) -> Self {
        fullScreen || pictureInPicture || handedOff ? .keep : .stop
    }
}

struct TrackSwitchGate<Value: Equatable> {
    struct Pending { let previous: Value; let target: Value; let position: Double; let autoplay: Bool; let id: UUID }
    private(set) var pending: Pending?
    mutating func begin(from: Value, to: Value, position: Double, autoplay: Bool) {
        let origin = pending?.previous ?? from
        pending = Pending(previous: origin, target: to, position: position.isFinite ? max(0, position) : 0,
                          autoplay: autoplay, id: UUID())
    }
    @discardableResult mutating func commit(ifReady ready: Bool, current: Value) -> Bool {
        guard ready, let pending, pending.target == current else { return false }
        self.pending = nil
        return true
    }
    mutating func rollback(for current: Value? = nil) -> Pending? {
        guard let pending, current == nil || current == pending.target else { return nil }
        self.pending = nil
        return pending
    }
    mutating func reset() { pending = nil }
}

enum PlaybackRemoteIntent {
    static func playIsNoop(requested: Bool, playing: Bool, buffering: Bool, interruption: Bool) -> Bool {
        requested && (playing || buffering) && !interruption
    }
    static func pauseIsNoop(requested: Bool, playing: Bool, buffering: Bool) -> Bool {
        !requested && !playing && !buffering
    }
}

enum FreeDragReturn {
    enum Claim: Equatable { case continueDrag, claim, yield }
    static let previewFraction = 0.44
    static let maxVelocity = 4800.0
    static let maxProgress = 0.999
    static let minScale = 0.60
    static let returnMs = 170
    static func referenceExtent(width: Double, height: Double) -> Double {
        max(1, min(width, height) * 0.80)
    }
    static func progress(dx: Double, dy: Double, width: Double, height: Double) -> Double {
        guard dx.isFinite, dy.isFinite, width > 1, height > 1 else { return 0 }
        let extent = referenceExtent(width: width, height: height)
        return min(maxProgress, max(0, hypot(dx, dy) / extent))
    }
    static func depthVelocity(dx: Double, dy: Double, vx: Double, vy: Double, extent: Double) -> Double {
        let distance = hypot(dx, dy)
        guard extent > 0, distance > 0, distance < extent * maxProgress else { return 0 }
        return max(0, (dx * vx + dy * vy) / (distance * extent))
    }
    static func shouldCommit(dx: Double, dy: Double, velocityX: Double, velocityY: Double,
                             width: Double, height: Double, density: Double = 3) -> Bool {
        guard dx.isFinite, dy.isFinite, width > 1, height > 1 else { return false }
        let d = max(0.5, density.isFinite ? density : 3)
        let short = min(width, height)
        let dist = hypot(dx, dy)
        let vx = velocityX.isFinite ? velocityX : 0
        let vy = velocityY.isFinite ? velocityY : 0
        let speed = hypot(vx, vy)
        let radial = dist > 1 ? (dx * vx + dy * vy) / dist : speed
        if radial < -520 * d && dist < short * 0.48 { return false }
        if speed >= 780 * d && radial >= 260 * d && dist >= 28 * d { return true }
        return dist >= short * 0.24
    }
    static func claim(enabled: Bool, downY: Double, playerBottom: Double, totalDx: Double, totalDy: Double,
                      touchSlop: Double, childConsumed: Bool, allowHorizontalSwipe: Bool,
                      allowPullDown: Bool, postScrollUnconsumedX: Double, postScrollUnconsumedY: Double,
                      density: Double) -> Claim {
        guard enabled else { return .yield }
        if playerBottom > 0, downY <= playerBottom { return .yield }
        guard totalDx.isFinite, totalDy.isFinite else { return .yield }
        let slop = max(1, touchSlop)
        let ax = abs(totalDx), ay = abs(totalDy), dist = hypot(totalDx, totalDy)
        if dist < slop { return .continueDrag }
        let horizontal = ax >= ay * 1.1
        let downward = totalDy > 0 && ay >= ax * 1.1
        let upward = totalDy < 0 && ay >= ax * 1.1
        if upward { return .yield }
        if !childConsumed {
            if horizontal && allowHorizontalSwipe { return .claim }
            if downward && allowPullDown { return .claim }
            return dist > slop * 2 ? .yield : .continueDrag
        }
        let boundary = 6 * max(1, density)
        if horizontal && allowHorizontalSwipe && abs(postScrollUnconsumedX) >= boundary && postScrollUnconsumedX * totalDx > 0 { return .claim }
        if downward && allowPullDown && postScrollUnconsumedY >= boundary { return .claim }
        if abs(postScrollUnconsumedX) < 0.5 && abs(postScrollUnconsumedY) < 0.5 && dist > slop * 1.6 { return .yield }
        return .continueDrag
    }
}

enum PlayerZoomInput {
    static func allowsPinch(ready: Bool, audioOnly: Bool, live: Bool, pictureInPicture: Bool, hasError: Bool) -> Bool {
        ready && !audioOnly && !live && !pictureInPicture && !hasError
    }
    static func allowsPan(scale: Double, pinching: Bool, controlsVisible: Bool, chapterPosition: Int,
                          startX: Double, startY: Double, width: Double, height: Double) -> Bool {
        guard scale > 1.01, !pinching, width > 0, height > 0 else { return false }
        guard controlsVisible else { return true }
        if chapterPosition == 2, startY < 72 { return false }
        if startY > height - 76 { return false }
        return startX >= 0 && startX <= width
    }
}

struct InlineCollapseState: Sendable {
    private(set) var offsetPx: Double
    private(set) var restoreRequested: Bool
    private(set) var layoutReconciled = false
    var autoPaused = false
    private var boundCid = 0
    private var lastRange = 0.0
    private var lastWidth = 0.0
    private var lastHeight = 0.0
    private var pendingFraction: Double?
    private var lastEnabled: Bool?
    init(offsetPx: Double = 0, restoreRequested: Bool = false) {
        self.offsetPx = offsetPx; self.restoreRequested = restoreRequested
    }
    var progress: Double {
        guard lastRange > 0 else { return offsetPx < 0 ? 1 : 0 }
        return min(1, max(0, -offsetPx / lastRange))
    }
    mutating func bindMedia(_ cid: Int) {
        guard cid > 0 else { return }
        if boundCid != 0 && boundCid != cid { reset() }
        boundCid = cid
    }
    mutating func updateOffset(_ value: Double) { offsetPx = value.isFinite ? min(0, value) : 0 }
    mutating func reset() { autoPaused = false; pendingFraction = nil; offsetPx = 0; restoreRequested = false; layoutReconciled = false }
    mutating func reconcileLayout(collapseEnabled: Bool, collapseRangePx: Double, widthPx: Double = 0, heightPx: Double = 0) {
        if lastEnabled == collapseEnabled, lastRange == collapseRangePx, lastWidth == widthPx, lastHeight == heightPx { return }
        lastEnabled = collapseEnabled
        let windowChanged = lastWidth > 0 && widthPx > 0 && (widthPx != lastWidth || heightPx != lastHeight)
        if !collapseEnabled { pendingFraction = nil }
        else if windowChanged || pendingFraction != nil {
            let fraction = pendingFraction ?? (lastRange > 0 ? min(1, max(0, -offsetPx / lastRange)) : 0)
            pendingFraction = collapseRangePx <= 0 ? fraction : nil
            offsetPx = -fraction * collapseRangePx
            layoutReconciled = false; restoreRequested = false
        }
        lastRange = collapseRangePx; lastWidth = widthPx; lastHeight = heightPx
        if offsetPx >= 0 { return }
        if !collapseEnabled { restore(); return }
        let minimum = -max(0, collapseRangePx)
        if offsetPx < minimum { offsetPx = minimum; layoutReconciled = true }
    }
    mutating func restore() { pendingFraction = nil; offsetPx = 0; restoreRequested = true; layoutReconciled = false }
    mutating func consume(_ delta: Double) -> Double {
        guard delta.isFinite, delta != 0, lastEnabled == true else { return 0 }
        restoreRequested = false; layoutReconciled = false
        let next = min(0, max(-lastRange, offsetPx + delta))
        let consumed = next - offsetPx
        offsetPx = next
        return consumed
    }
    static func preScroll(currentOffsetPx: Double, deltaPx: Double, minOffsetPx: Double, enabled: Bool, fullscreen: Bool) -> Double {
        guard enabled, !fullscreen, deltaPx < 0, currentOffsetPx > minOffsetPx else { return 0 }
        return max(deltaPx, minOffsetPx - currentOffsetPx)
    }
    static func postScroll(currentOffsetPx: Double, deltaPx: Double, minOffsetPx: Double, enabled: Bool, fullscreen: Bool) -> Double {
        guard enabled, !fullscreen, deltaPx > 0, currentOffsetPx < 0 else { return 0 }
        return min(deltaPx, -currentOffsetPx)
    }
}

struct TabletVideoLayoutPolicy: Equatable, Sendable {
    let primaryRatio: Double
    let playerMaxWidthDp: Int
    let infoMaxWidthDp: Int
    let useTabletopLayout: Bool
    static func resolve(widthDp: Int, heightDp: Int = Int.max, tabletop: Bool = false) -> Self {
        if widthDp >= 1600 { return Self(primaryRatio: 0.66, playerMaxWidthDp: 1240, infoMaxWidthDp: 1160, useTabletopLayout: tabletop) }
        if !tabletop, heightDp > 0, heightDp < 480 { return Self(primaryRatio: 0.56, playerMaxWidthDp: 1080, infoMaxWidthDp: 1000, useTabletopLayout: false) }
        return Self(primaryRatio: tabletop ? 0.55 : 0.72, playerMaxWidthDp: 1080, infoMaxWidthDp: 1000, useTabletopLayout: tabletop)
    }
    static func theaterPlayerSize(availableWidthDp: Double, screenHeightDp: Int, theater: Bool,
                                  tabletop: Bool, maxWidthDp: Int) -> (width: Double, height: Double) {
        let safeWidth = max(1, availableWidthDp)
        if !theater {
            if !tabletop, screenHeightDp > 0, screenHeightDp < 480 {
                let cap = max(180, Double(screenHeightDp) * 0.68)
                let width = min(safeWidth, Double(maxWidthDp), cap * 16 / 9)
                return (width, width * 9 / 16)
            }
            let width = min(safeWidth, Double(maxWidthDp))
            return (width, width * 9 / 16)
        }
        let cap = max(240, Double(screenHeightDp) * 0.68)
        let width = min(safeWidth, cap * 16 / 9)
        return (width, width * 9 / 16)
    }
    static func shouldDockTabletopControls(tabletop: Bool, lowerHeightDp: Int, companionPane: Bool) -> Bool {
        tabletop && !companionPane && lowerHeightDp >= 180 + 79
    }
}

enum VideoStatusBarBackdrop {
    static let blurRadius = 24.0
    static let scrimAlpha = 0.34
    static func shouldRenderBlur(hasFrame: Bool, hasCover: Bool, collapseProgress: Double,
                                 reduceTransparency: Bool, increasedContrast: Bool) -> Bool {
        guard !reduceTransparency, !increasedContrast, collapseProgress < 1 else { return false }
        return hasFrame || hasCover
    }
    static func fallbackOpacity(reduceTransparency: Bool, increasedContrast: Bool) -> Double {
        reduceTransparency || increasedContrast ? 1.0 : 0.78
    }
    static func topStripHeight(containerHeight: Double, viewportHeight: Double, fill: Bool) -> Double {
        guard !fill, containerHeight > 0, viewportHeight > 0 else { return 0 }
        let leftover = max(0, containerHeight - viewportHeight)
        return leftover <= 1 ? 0 : (leftover / 2).rounded(.down)
    }
}
