// GPL-3.0 · FullscreenPlayerOverlay, VideoPlayerSectionPolicy and BottomControlBar.
import UIKit
import AVKit

// Own only the recognizers and controls that we install on the presentation
// controller. Leave AVKit's transport, dismissal and accessibility views intact.
@MainActor final class FullscreenTools:NSObject,UIGestureRecognizerDelegate {
    private let engine:Transport
    private let track = UIPanGestureRecognizer()
    private let hold = UILongPressGestureRecognizer()
    private let reveal = UITapGestureRecognizer()
    private let button = UIButton(type:.system)
    private let feedback = UILabel()
    private let dim = UIView()
    private var hide:Task<Void,Never>?
    private var hideHint:Task<Void,Never>?
    private var mode:ScreenDrag?
    private var anchor:Double = 0
    private var key:String?
    private var savedRate:Float?
    private var startX:CGFloat = 0
    private var lastStep:Int?
    private let selection = UISelectionFeedbackGenerator()

    init(engine:Transport) { self.engine = engine }
    func mount(_ host:UIView,overlay:UIView?) {
        if let overlay {
            dim.frame = overlay.bounds
            dim.autoresizingMask = [.flexibleWidth,.flexibleHeight]
            dim.isUserInteractionEnabled = false
            dim.backgroundColor = .black
            dim.alpha = 0
            overlay.insertSubview(dim,at:0)
        }
        feedback.backgroundColor = UIColor.black.withAlphaComponent(0.75)
        feedback.textColor = .white
        feedback.font = .monospacedDigitSystemFont(ofSize:17,weight:.semibold)
        feedback.textAlignment = .center
        feedback.layer.cornerRadius = 12
        feedback.clipsToBounds = true
        feedback.isUserInteractionEnabled = false
        feedback.isHidden = true
        feedback.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(feedback)
        button.setImage(UIImage(systemName:"slider.horizontal.3"),for:.normal)
        button.backgroundColor = UIColor.black.withAlphaComponent(0.58)
        button.tintColor = .white
        button.layer.cornerRadius = 22
        button.accessibilityIdentifier = "full-screen-tools"
        button.accessibilityLabel = "全屏播放设置"
        button.accessibilityValue = String(format:"%g×",engine.rate)
        button.showsMenuAsPrimaryAction = true
        button.menu = UIMenu(children:[UIDeferredMenuElement.uncached { [weak self] reply in
            guard let self else { reply([]); return }
            self.showTools()
            reply(self.actions())
        }])
        button.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(button)
        NSLayoutConstraint.activate([
            button.trailingAnchor.constraint(equalTo:host.safeAreaLayoutGuide.trailingAnchor,constant:-12),
            button.centerYAnchor.constraint(equalTo:host.centerYAnchor,constant:-48),
            button.heightAnchor.constraint(equalToConstant:44),button.widthAnchor.constraint(equalToConstant:44),
            feedback.widthAnchor.constraint(equalToConstant:198),feedback.heightAnchor.constraint(equalToConstant:48),
            feedback.centerXAnchor.constraint(equalTo:host.centerXAnchor),
            feedback.centerYAnchor.constraint(equalTo:host.centerYAnchor,constant:-48)
        ])
        track.maximumNumberOfTouches = 1
        track.addTarget(self,action:#selector(drag(_:)))
        hold.minimumPressDuration = 0.42
        hold.allowableMovement = 12
        hold.addTarget(self,action:#selector(press(_:)))
        reveal.addTarget(self,action:#selector(showTools))
        for gesture in [track,hold,reveal] as [UIGestureRecognizer] {
            gesture.delegate = self
            gesture.allowedTouchTypes = [NSNumber(value:UITouch.TouchType.direct.rawValue)]
            gesture.cancelsTouchesInView = false
            host.addGestureRecognizer(gesture)
        }
        showTools()
    }
    func unmount() {
        releaseRate()
        hide?.cancel()
        hideHint?.cancel()
        for gesture in [track,hold,reveal] as [UIGestureRecognizer] { gesture.view?.removeGestureRecognizer(gesture) }
        for view in [feedback,button,dim] as [UIView] { view.removeFromSuperview() }
    }
    @objc private func showTools() {
        hide?.cancel()
        button.isHidden = engine.storyPrompt != nil || engine.live
        guard !UIAccessibility.isVoiceOverRunning else { return }
        hide = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(5)) } catch { return }
            self?.button.isHidden = true
        }
    }
    private func hint(_ value:String) {
        feedback.text = value
        feedback.isHidden = false
        hideHint?.cancel()
        hideHint = Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(1100)) } catch { return }
            self?.feedback.isHidden = true
        }
    }
    private func actions() -> [UIMenuElement] {
        let entry = engine.source?.key
        func action(_ title:String,checked:Bool = false,run:@escaping @MainActor (Transport)->Void) -> UIAction {
            UIAction(title:title,state:checked ? .on : .off) { [weak self] _ in
                guard let self,self.engine.source?.key == entry,self.engine.storyPrompt == nil else { return }
                run(self.engine)
                self.button.accessibilityValue = String(format:"%g×",self.engine.rate)
                self.showTools()
            }
        }
        var result:[UIMenuElement] = []
        if engine.error != nil { result.append(action("重新播放") { $0.retry() }) }
        if engine.compatible { result.append(action("恢复原线路") { $0.returnFromMP4() }) }
        if engine.canTryMP4 { result.append(action("兼容播放 · 公开 MP4") { $0.switchToMP4() }) }
        guard engine.ready,!engine.live else { return result }
        result.append(UIMenu(title:"播放倍速",children:Pai.speeds.map { speed in
            action(String(format:"%g×",speed),checked:engine.rate == speed) { $0.speed(speed) }
        }))
        if !engine.compatible && !engine.usingProjection && !engine.checkingMP4 {
            if !engine.qualities.isEmpty {
                result.append(UIMenu(title:"清晰度",children:engine.qualities.map { id in
                    action(Pai.quality[id] ?? String(id),checked:engine.quality == id) { $0.changeQuality(id) }
                }))
            }
            if !engine.audioOptions.isEmpty {
                var choices = engine.audioOptions.map { option in
                    action(option.label,checked:engine.audioRequest == option.id) { $0.changeAudio(option.id) }
                }
                if engine.ordinaryAudio {
                    choices.insert(action("自动",checked:engine.audioRequest == Pai.autoAudio) { $0.changeAudio(Pai.autoAudio) },at:0)
                }
                result.append(UIMenu(title:"音质",children:choices))
            }
        }
        let subtitles = engine.subtitles
        if subtitles.primary != nil || subtitles.secondary != nil {
            let modes = CaptionMode.allCases.filter { (!$0.first || subtitles.primary != nil) && (!$0.second || subtitles.secondary != nil) }
            result.append(UIMenu(title:"字幕",children:modes.map { mode in
                action(mode.label,checked:subtitles.mode == mode) { $0.subtitles.display(mode) }
            }))
        }
        let bullets = UserDefaults.standard.object(forKey:"danmaku") as? Bool ?? true
        result.append(action(bullets ? "关闭弹幕" : "开启弹幕") { _ in UserDefaults.standard.set(!bullets,forKey:"danmaku") })
        if let source = engine.source,engine.episodeGuide.available {
            let groups:[UIMenuElement] = engine.episodeGuide.groups.map { section in
                let active = engine.episodeGuide.current(source,collection:section.id >= 0)?.id
                let rows:[UIMenuElement] = section.rows.map { row in
                    action(row.number + "  " + row.title,checked:row.id == active) {
                        if active != row.id { $0.selectEpisode(row) }
                    }
                }
                if rows.count <= 50 { return UIMenu(title:section.name,children:rows) }
                let ranges:[UIMenuElement] = stride(from:0,to:rows.count,by:50).map { index in
                    let end = min(index+50,rows.count)
                    return UIMenu(title:"\(index+1) – \(end)",children:Array(rows[index..<end]))
                }
                return UIMenu(title:section.name,children:ranges)
            }
            result.append(UIMenu(title:"选集与合集",children:groups))
        }
        return result
    }
    func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,shouldReceive touch:UITouch) -> Bool {
        var node = touch.view
        while let view = node {
            if view is UIControl { return false }
            node = view.superview
        }
        return true
    }
    func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,shouldRecognizeSimultaneouslyWith other:UIGestureRecognizer) -> Bool {
        gestureRecognizer === reveal
    }
    func gestureRecognizerShouldBegin(_ gesture:UIGestureRecognizer) -> Bool {
        guard engine.inFullScreen,engine.storyPrompt == nil,!engine.storySwitching,let view = gesture.view else { return false }
        if gesture === reveal { return !engine.live }
        guard engine.ready,!engine.live,gesture.numberOfTouches == 1 else { return false }
        let size = view.bounds.size
        let point = gesture.location(in:view)
        let delta = gesture === track ? track.translation(in:view) : .zero
        let x = point.x-delta.x,y = point.y-delta.y
        guard ScreenDrag.accepts(x:x,y:y,width:size.width,height:size.height) else { return false }
        let prefs = UserDefaults.standard
        if gesture === hold {
            return engine.playing && !engine.buffering && prefs.object(forKey:"holdToSpeed") as? Bool != false
        }
        guard savedRate == nil,prefs.object(forKey:"screenDrags") as? Bool != false else { return false }
        mode = ScreenDrag.mode(x:x,width:size.width,dx:delta.x,dy:delta.y)
        if mode == .seek { return engine.duration > 0 }
        return mode != nil
    }
    @objc private func drag(_ gesture:UIPanGestureRecognizer) {
        guard let view = gesture.view,let mode else { return }
        if gesture.state == .cancelled || gesture.state == .failed { self.mode = nil; feedback.isHidden = true; return }
        if gesture.state == .began {
            key = engine.source?.key
            lastStep = nil
            switch mode {
            case .seek: anchor = engine.clock
            case .volume: anchor = Double(engine.volume)
            case .shade: anchor = 1 - dim.alpha
            }
        }
        guard key == engine.source?.key,engine.ready,engine.storyPrompt == nil else { self.mode = nil; return }
        let size = view.bounds.size
        let delta = gesture.translation(in:view)
        let point = gesture.location(in:view)
        switch mode {
        case .seek:
            let fixed = UserDefaults.standard.integer(forKey:"fixedSwipeSeconds")
            guard let target = ScreenDrag.target(start:anchor,duration:engine.duration,dx:delta.x,width:size.width,fixed:fixed) else { return }
            let cancel = ScreenDrag.cancel(x:point.x,y:point.y,width:size.width,height:size.height)
            if !cancel,lastStep != Int(target) { selection.selectionChanged(); lastStep = Int(target) }
            hint(cancel ? "松手取消" : Format.clock(Int(target)) + " / " + Format.clock(Int(engine.duration)))
            if gesture.state == .ended,!cancel,ScreenDrag.commit(start:anchor,target:target) { engine.seek(target) }
        case .volume:
            let level = max(0,min(1,anchor-delta.y/max(1,size.height)))
            engine.adjustVolume(Float(level)-engine.volume)
            if level > 0 { engine.player.isMuted = false }
            hint("音量 \(Int(level*100))%")
        case .shade:
            let level = max(0.1,min(1,anchor-delta.y/max(1,size.height)))
            dim.alpha = 1-level
            hint("画面亮度 \(Int(level*100))%")
        }
        if gesture.state == .ended { self.mode = nil }
    }
    @objc private func press(_ gesture:UILongPressGestureRecognizer) {
        if gesture.state == .began {
            savedRate = engine.rate
            key = engine.source?.key
            startX = gesture.location(in:gesture.view).x
            selection.selectionChanged()
        }
        guard gesture.state == .began || gesture.state == .changed,engine.ready,
              engine.source?.key == key,engine.storyPrompt == nil else { releaseRate(); return }
        let target = ScreenDrag.temporaryRate(gesture.location(in:gesture.view).x - startX)
        if engine.rate != target { engine.speed(target) }
        hint(String(format:"临时 %g×",target))
    }
    private func releaseRate() {
        guard let saved = savedRate else { return }
        savedRate = nil
        engine.speed(saved)
        hint(String(format:"恢复 %g×",saved))
    }
}
