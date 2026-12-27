// GPL-3.0 · SsdpCastClient, DlnaCastPlugin and CastPluginApi.
import Foundation
import Observation

// Keep SOAP off the account's Service session. Discovery pins the address
// of the description and the control endpoint to the same LAN IPv4 host.
private enum PlayerDLNAExchange {
    typealias Link = PlayerDLNAMonitorPolicy.Link
    static func routes(_ device:PlayerDLNADevice) -> Set<Link> {
        guard device.googleRoute == nil,let host = device.location.host,let ip = PlayerDLNALink.parse(host),
              PlayerDLNALocalHTTP.isLocal(device.controlURL,matching:host) else { return [] }
        return Set(PlayerDLNALink.interfaces().filter { $0.contains(ip) }.map {
            Link(index:$0.index,address:$0.address,mask:$0.mask)
        })
    }
    static func send(_ action:PlayerDLNAProtocol.Action,to device:PlayerDLNADevice,
                     on link:Link?,
                     relay:PlayerCastRelay? = nil) async throws
        -> PlayerDLNAProtocol.Reply {
        try Task.checkCancellation()
        guard let link,link.status(routes(device)) == .present,
              device.googleRoute == nil,let host = device.location.host,
              PlayerDLNALocalHTTP.isLocal(device.location),
              PlayerDLNALocalHTTP.isLocal(device.controlURL,matching:host)
        else { throw URLError(.badURL) }
        if case .setURL(let url,_,_) = action {
            guard relay?.allows(url,for:device) ?? PlayerDLNAProtocol.validMedia(url) else {
                throw URLError(.unsupportedURL)
            }
        }
        var request = try PlayerDLNAProtocol.request(action,device:device,relay:relay?.policy)
        guard request.httpMethod == "POST",request.url == device.controlURL,
              request.value(forHTTPHeaderField:"Cookie") == nil,
              request.value(forHTTPHeaderField:"Proxy-Authorization") == nil,
              request.value(forHTTPHeaderField:"Authorization") == nil else { throw URLError(.badURL) }
        request.httpShouldHandleCookies = false
        request.allowsCellularAccess = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 8
        let bytes = try await PlayerDLNALocalHTTP.send(request,matching:host,maxBytes:262_144)
        try Task.checkCancellation()
        guard link.status(routes(device)) == .present else { throw URLError(.networkConnectionLost) }
        return try PlayerDLNAProtocol.response(bytes,action:action,device:device)
    }
}

@MainActor @Observable final class PlayerDLNAController {
    private typealias ReceiverTrack = PlayerCastContinuationPolicy.ReceiverTrack
    private(set) var sessionID:UUID?
    private(set) var device:PlayerDLNADevice?
    private(set) var title = ""
    private(set) var relaying = false
    @ObservationIgnored private let google = PlayerGoogleCast()
    @ObservationIgnored private var relay:PlayerCastRelay?
    // LocalProxyServer.preparingCast: keep the confirmed source available
    // while the candidate is being negotiated. Both are owned on disconnect.
    private var preparingRelay:PlayerCastRelay?
    var hasLocalRelay:Bool { relaying || preparingRelay != nil }
    private(set) var busy = false
    private(set) var checkingReceiver = false
    private(set) var isPlaying = false
    private(set) var isBuffering = false
    private(set) var position:Double = 0
    private(set) var duration:Double = 0
    private(set) var bufferedPosition:Double = 0
    private(set) var canSeek = false
    private(set) var issue:String?
    private(set) var failedAtReceiver = false
    private(set) var confirmedPosition:Double?
    private(set) var pendingPosition:Double?
    private(set) var lastStop:PlayerCastContinuationPolicy.Stop?
    var active:Bool { sessionID != nil && device != nil }

    @ObservationIgnored private var command:Task<Bool,Never>?
    private(set) var commandID = UUID()
    @ObservationIgnored private var poll:Task<Void,Never>?
    @ObservationIgnored private var pollID = UUID()
    @ObservationIgnored private var background = false
    @ObservationIgnored private var missed = 0
    @ObservationIgnored private var monitor = PlayerDLNAMonitorPolicy()
    @ObservationIgnored private var sessionLink:PlayerDLNAMonitorPolicy.Link?
    private(set) var contact = PlayerDLNAMonitorPolicy.Contact.current
    private(set) var acceptedRequest:UUID?
    @ObservationIgnored private var track:ReceiverTrack?
    private static let missingStatus = "暂时无法获取电视状态，请确认两端仍在同一局域网"
    private static let changedNetwork = "局域网接口或地址已变化，已断开本机控制。请重新搜索电视。"
    private static let replacementPending = "暂时无法确认电视是否换片，已保留原投屏，等待重新连接"

    private static let receiverFailure = "电视报告播放错误，请检查设备是否支持当前线路，或重新投送"
    private func failure(_ error:Error,for action:PlayerDLNAProtocol.Action,or fallback:String) -> String {
        (error as? PlayerDLNAProtocol.Rejection)?.message(for:action) ?? fallback
    }
    private func installRelay(_ next:PlayerCastRelay?) {
        let previous = relay
        relay = next
        preparingRelay = nil
        relaying = next != nil
        if previous !== next { previous?.stop() }
    }
    private func relayLost(_ ended:PlayerCastRelay) {
        if relay === ended {
            disconnect()
            issue = "局域网中转已中断，请重新选择电视"
        } else if preparingRelay === ended {
            // A failed candidate cannot tear down an earlier working source.
            cancelCommand()
            issue = "新中转连接已中断，请检查本地网络后重试"
            if active { beginPolling(delayFirst:background) }
        }
    }
    // The picker is a snapshot. DHCP reuse, a reboot or a second renderer
    // at the old address must never silently receive a new media URL.
    private func confirmReceiver(_ target:PlayerDLNADevice,ticket:UUID,on link:PlayerDLNAMonitorPolicy.Link?) async -> Bool {
        guard current(ticket) else { return false }
        guard let link,link.status(PlayerDLNAExchange.routes(target)) == .present else {
            issue = Self.missingStatus
            return false
        }
        checkingReceiver = true
        defer { if commandID == ticket { checkingReceiver = false } }
        do {
            let matches = try await PlayerDLNADiscovery.confirms(target)
            guard current(ticket) else { return false }
            guard link.status(PlayerDLNAExchange.routes(target)) == .present else {
                issue = Self.missingStatus
                return false
            }
            if matches { return true }
            if device == target {
                reset()
                issue = "原电视的设备信息已变化，已断开控制，请重新搜索并选择电视"
            } else {
                issue = "所选电视的设备信息已变化，未投送视频，请重新搜索并选择电视"
            }
        } catch {
            if current(ticket) { issue = "无法读取电视的设备信息，请确认电视已联网，再重试或重新搜索" }
        }
        return false
    }
    // A previous renderer might be playing something started by somebody
    // else. Do not pause it without a fresh, matching TrackURI.
    private func pausePrevious(_ device:PlayerDLNADevice,track:ReceiverTrack?,ticket:UUID,
                               session:UUID,permitted:@MainActor () -> Bool) async -> Bool {
        guard let track,current(ticket),permitted(),sessionID == session,self.device == device else { return false }
        do {
            guard sessionLink?.status(PlayerDLNAExchange.routes(device)) == .present,
                  try await PlayerDLNADiscovery.confirms(device),
                  current(ticket),permitted(),sessionID == session,self.device == device else { return false }
            let info = try await PlayerDLNAExchange.send(.position,to:device,on:sessionLink)
            guard current(ticket),permitted(),sessionID == session,self.device == device,
                  track.matches(info.trackURI) else { return false }
            _ = try await PlayerDLNAExchange.send(.pause,to:device,on:sessionLink)
            return current(ticket)
        } catch { return false }
    }

    // A relay owns the selected resources only for this TV session.
    // Commands after setup use only the session identity, not signed URLs.
    @discardableResult
    func cast(to device:PlayerDLNADevice,url:URL,title:String,creator:String = "",
              start:Double = 0,autoplay:Bool = true,relay:PlayerCastRelay? = nil,
              requestID:UUID,replacing previous:UUID? = nil,
              moving:Bool = false,permitted:@escaping @MainActor () -> Bool = { true }) async -> Bool {
        if let relay,self.relay === relay || preparingRelay === relay { return false }
        defer {
            if let relay {
                if preparingRelay === relay { preparingRelay = nil }
                if self.relay !== relay { relay.stop() }
            }
        }
        guard !busy,!Task.isCancelled,permitted() else { return false }
        let old = self.device
        if let previous {
            guard active,sessionID == previous,let old else { return false }
            if moving {
                guard device.googleRoute == nil,old.googleRoute == nil,
                      !old.sameRenderer(as:device) else { return false }
            } else if old != device { return false }
        } else if active || moving { issue = "请先停止当前投屏或断开控制"; return false }
        guard relay?.allows(url,for:device) ?? PlayerDLNAProtocol.validMedia(url),
              let identity = ReceiverTrack(url) else {
            issue = "此播放地址不适合直接投屏"
            return false
        }
        let label = title.trimmed.or("BiliPai Video")
        let requestedStart = start.isFinite && start > 0 && start <= 31_536_000 ? start : 0
        let requestedPlay = autoplay
        let routes = PlayerDLNAExchange.routes(device)
        let targetLink = routes.count == 1 ? routes.first : nil
        if device.googleRoute == nil {
            guard targetLink != nil else {
                issue = "未能确定电视所在的局域网，请检查网络后重新搜索"
                return false
            }
            if previous != nil,!moving,targetLink != sessionLink {
                reset()
                issue = Self.changedNetwork
                return false
            }
        }
        if let relay {
            let watching = relay.observeLoss { [weak self,weak relay] in
                if let relay { self?.relayLost(relay) }
            }
            guard watching else { issue = "本机中转已失效，请重新投送"; return false }
            preparingRelay = relay
        }
        return await run { [self] ticket in
            guard permitted() else { return false }
            var initial = requestedStart
            var autoplay = requestedPlay
            let setURL = PlayerDLNAProtocol.Action.setURL(url,label,creator)
            do {
                if device.googleRoute != nil {
                    let request = GoogleCastPolicy.Request(url:url,title:label,creator:creator,
                        contentType:relay?.contentType ?? "video/mp4",startMS:Int(initial*1000),autoplay:autoplay)
                    let session = try await google.load(request,on:device,replacing:previous)
                    guard current(ticket) else {
                        if google.snapshot(session)?.sessionID == session { google.disconnect() }
                        return false
                    }
                    installRelay(relay)
                    self.device = device
                    self.title = request.title
                    self.sessionID = session
                    self.acceptedRequest = requestID
                    self.track = identity
                    sessionLink = nil
                    contact = .current
                    pendingPosition = nil
                    confirmedPosition = nil
                    failedAtReceiver = false
                    missed = 0
                    return refreshGoogle(session)
                }
                guard await confirmReceiver(device,ticket:ticket,on:targetLink),current(ticket),permitted() else { return false }
                if moving,let previous,let old {
                    guard sessionID == previous,self.device == old else { return false }
                    let status = try? await PlayerDLNAExchange.send(.transport,to:old,on:sessionLink)
                    guard current(ticket),permitted(),sessionID == previous,self.device == old,
                          await inspectReceiver(old,id:previous,ticket:ticket,requireIdentity:true),
                          current(ticket),sessionID == previous,permitted() else { return false }
                    guard let transfer = ReceiverTrack.transfer(transport:status,confirmed:confirmedPosition,
                                                               duration:duration) else {
                        confirmedPosition = nil
                        issue = "无法确认原电视的播放状态和进度，未切换电视，请稍后重试"
                        return false
                    }
                    initial = transfer.position
                    autoplay = transfer.autoplay
                    isPlaying = transfer.autoplay
                    isBuffering = false
                }
                // The same LAN endpoint may now be playing someone else's
                // video. Check the old session before overwriting its URI.
                if let previous,!moving {
                    guard await inspectReceiver(device,id:previous,ticket:ticket,requireIdentity:true),
                          current(ticket),sessionID == previous,permitted() else { return false }
                }
                _ = try await PlayerDLNAExchange.send(setURL,to:device,on:targetLink,relay:relay)
            } catch {
                if current(ticket) {
                    issue = failure(error,for:setURL,or:"未能确认电视已接收视频，请检查设备及本地网络权限")
                }
                return false
            }
            guard current(ticket) else { return false }
            var positioned = false
            var started = false
            var playFailed = false
            if let previous,!moving {
                // SsdpCastClient.attachSession follows the requested playback
                // action. Never repeat a Play whose reply might have been lost.
                guard sessionID == previous,self.device == device,let prior = track,permitted() else { return false }
                if autoplay {
                    do {
                        _ = try await PlayerDLNAExchange.send(.play,to:device,on:targetLink)
                        started = true
                    } catch {
                        guard current(ticket),sessionID == previous else { return false }
                        playFailed = true
                        issue = failure(error,for:.play,or:"电视未确认新视频的播放，请查看设备状态")
                    }
                }
                guard current(ticket),sessionID == previous,permitted() else { return false }
                let change = await replacement(on:device,session:previous,ticket:ticket,
                    from:prior,to:identity,acknowledged:!playFailed)
                guard current(ticket),sessionID == previous,permitted() else { return false }
                switch change {
                case .adopt:break
                case .keepPrevious:
                    issue = "电视仍在使用原视频，已保留原投屏"
                    return false
                case .unconfirmed:
                    confirmedPosition = nil
                    canSeek = false
                    contact = .unconfirmed
                    issue = Self.replacementPending
                    return false
                case .detach:
                    reset()
                    issue = "电视已改播其他内容，已断开本机控制"
                    return false
                }
            }
            if moving,let previous,let old {
                // Keep the old session and relay usable until the replacement
                // has accepted the requested state. Never retry a lost Play.
                guard sessionID == previous,self.device == old,permitted() else { return false }
                if autoplay {
                    do { _ = try await PlayerDLNAExchange.send(.play,to:device,on:targetLink) }
                    catch {
                        if current(ticket) {
                            issue = failure(error,for:.play,or:"新电视未确认播放，仍控制原电视。请查看两台设备的状态")
                        }
                        return false
                    }
                    guard current(ticket),sessionID == previous,permitted() else { return false }
                }
                // A slow response from the old receiver must not hold the
                // new one at the opening credits. Seek exactly once.
                if initial >= 1 {
                    do {
                        _ = try await PlayerDLNAExchange.send(.seek(initial),to:device,on:targetLink)
                        positioned = true
                    } catch {
                        guard current(ticket) else { return false }
                        issue = failure(error,for:.seek(initial),or:"新电视已接收视频，但未能跳到原播放位置")
                    }
                    guard current(ticket),sessionID == previous,permitted() else { return false }
                }
                guard targetLink?.status(PlayerDLNAExchange.routes(device)) == .present else {
                    issue = "新电视的网络连接已变化，未暂停原电视，请检查两台设备的状态"
                    return false
                }
                if isPlaying || isBuffering {
                    let paused = await pausePrevious(old,track:track,ticket:ticket,session:previous,permitted:permitted)
                    guard current(ticket),sessionID == previous,permitted() else { return false }
                    if !paused {
                        let warning = "新电视已接收，未能确认原电视是否暂停，请查看原设备"
                        issue = [issue,warning].compactMap { $0 }.joined(separator:"。")
                    }
                }
            }
            // The device already accepted the URI. Even if Play is rejected,
            // keep Stop and manual Play available for this exact session.
            guard relay?.allows(url,for:device) ?? true else {
                issue = "本机中转已中断，请重新投送"
                return false
            }
            installRelay(relay)
            isPlaying = started || (moving && autoplay)
            isBuffering = false
            pendingPosition = !positioned && initial >= 1 ? initial.rounded(.down) : nil
            confirmedPosition = nil
            failedAtReceiver = false
            duration = 0
            position = positioned ? initial.rounded(.down) : 0
            bufferedPosition = position
            canSeek = false
            missed = 0
            self.device = device
            self.title = label
            sessionLink = targetLink
            contact = .current
            sessionID = UUID()
            acceptedRequest = requestID
            monitor = PlayerDLNAMonitorPolicy()
            track = identity
            if playFailed { return false }
            if autoplay && previous == nil {
                guard permitted() else { return false }
                do {
                    _ = try await PlayerDLNAExchange.send(.play,to:device,on:targetLink)
                    guard current(ticket) else { return false }
                    isPlaying = true
                } catch {
                    if current(ticket) {
                        issue = failure(error,for:.play,or:"电视已接收地址，但未确认播放。可在电视上查看或手动播放")
                    }
                    return false
                }
            }
            if !moving,initial >= 1,permitted() {
                do {
                    _ = try await PlayerDLNAExchange.send(.seek(initial),to:device,on:targetLink)
                    guard current(ticket) else { return false }
                    position = initial.rounded(.down)
                    pendingPosition = nil
                    bufferedPosition = position
                } catch {
                    guard current(ticket) else { return false }
                    let message = failure(error,for:.seek(initial),or:"电视已接收视频，但未能跳到原播放位置")
                    issue = [issue,message].compactMap { $0 }.joined(separator:"。")
                }
            }
            return current(ticket)
        }
    }

    @discardableResult func play(_ id:UUID) async -> Bool { await control(.play,id:id) }
    @discardableResult func pause(_ id:UUID) async -> Bool { await control(.pause,id:id) }
    @discardableResult func stop(_ id:UUID,resume:Bool = false) async -> Bool {
        await control(.stop,id:id,returning:resume)
    }
    @discardableResult
    func seek(_ seconds:Double,session id:UUID) async -> Bool {
        guard id == sessionID,!busy,canSeek,seconds.isFinite,duration > 0 else { return false }
        return await control(.seek(min(duration,max(0,seconds)).rounded(.down)),id:id)
    }

    // Called on privacy lock, account changes, permission revocation or when
    // the user chooses to leave the TV playing and detach local controls.
    private func cancelCommand() {
        commandID = UUID()
        checkingReceiver = false
        command?.cancel()
        command = nil
        preparingRelay?.stop()
        preparingRelay = nil
        busy = false
    }
    func disconnect() {
        cancelCommand()
        reset()
        issue = nil
    }
    func setBackground(_ value:Bool) {
        guard background != value else { return }
        background = value
        if active,!value,!busy {
            // The first resumed poll must reacquire a handoff position.
            confirmedPosition = nil
            canSeek = false
        }
        if active && !busy { beginPolling(delayFirst:value) }
    }
    private func reset() {
        cancelPolling()
        google.disconnect()
        preparingRelay?.stop()
        preparingRelay = nil
        relay?.stop()
        relay = nil
        relaying = false
        sessionID = nil
        acceptedRequest = nil
        lastStop = nil
        failedAtReceiver = false
        confirmedPosition = nil
        pendingPosition = nil
        monitor = PlayerDLNAMonitorPolicy()
        sessionLink = nil
        contact = .current
        device = nil
        title = ""
        track = nil
        missed = 0
        isPlaying = false
        isBuffering = false
        position = 0
        bufferedPosition = 0
        duration = 0
        canSeek = false
    }
    private func current(_ ticket:UUID) -> Bool {
        ticket == commandID && !Task.isCancelled
    }
    private func run(_ body:@escaping @MainActor (UUID) async -> Bool) async -> Bool {
        guard !busy,!Task.isCancelled else { return false }
        cancelPolling()
        let ticket = UUID()
        commandID = ticket
        lastStop = nil
        busy = true
        issue = nil
        let work = Task { @MainActor [weak self] in
            guard self?.current(ticket) == true else { return false }
            return await body(ticket)
        }
        command = work
        let success = await withTaskCancellationHandler(operation:{
            await work.value
        },onCancel:{ [weak self] in
            work.cancel()
            Task { @MainActor [weak self] in
                // Revoke only this request's uncommitted listener. An
                // accepted session can outlive the device picker.
                guard let self,self.commandID == ticket else { return }
                self.preparingRelay?.stop()
                self.preparingRelay = nil
            }
        })
        guard ticket == commandID else { return false }
        command = nil
        busy = false
        if active { beginPolling(delayFirst:background) }
        return success && !Task.isCancelled
    }
    private func control(_ action:PlayerDLNAProtocol.Action,id:UUID,returning:Bool = false) async -> Bool {
        guard sessionID == id,let device,!busy,!contact.suspended else { return false }
        return await run { [self] ticket in
            guard current(ticket),sessionID == id else { return false }
            if device.googleRoute != nil {
                let command:GoogleCastPolicy.Command
                switch action {
                case .play:command = .play
                case .pause:command = .pause
                case .stop:
                    guard refreshGoogle(id) else { return false }
                    if returning && confirmedPosition == nil {
                        issue = Self.noReturnTime
                        return false
                    }
                    command = .stop
                case .seek(let value):
                    guard value.isFinite,value >= 0,value <= 31_536_000 else { return false }
                    command = .seek(Int(value*1000))
                default:return false
                }
                do { try await google.send(command,id:id) }
                catch {
                    if current(ticket),sessionID == id,refreshGoogle(id) {
                        issue = "Google Cast 未确认操作，请查看电视上的播放状态"
                    }
                    return false
                }
                guard current(ticket),sessionID == id else { return false }
                if command == .stop { stopped(id); return true }
                return refreshGoogle(id)
            }
            // A button can interrupt a poll or arrive just after the TV
            // changed its own content. Never stop from a cached clock.
            var transferable = true
            if case .stop = action {
                let status = try? await PlayerDLNAExchange.send(.transport,to:device,on:sessionLink)
                guard current(ticket),sessionID == id else { return false }
                transferable = ReceiverTrack.canReturn(state:status?.state,failed:status?.failed == true)
            }
            guard await inspectReceiver(device,id:id,ticket:ticket,requireIdentity:returning),
                  current(ticket),sessionID == id else { return false }
            if !transferable { confirmedPosition = nil }
            if returning && (confirmedPosition == nil || failedAtReceiver || isBuffering) {
                issue = Self.noReturnTime
                return false
            }
            do {
                _ = try await PlayerDLNAExchange.send(action,to:device,on:sessionLink)
            } catch {
                guard current(ticket),sessionID == id else { return false }
                issue = failure(error,for:action,or:"电视未确认本次操作，请查看设备上的播放状态")
                return false
            }
            guard current(ticket),sessionID == id else { return false }
            switch action {
            case .play:isPlaying = true; isBuffering = false
            case .pause:isPlaying = false; isBuffering = false
            case .seek(let seconds):
                position = seconds
                // A Seek acknowledgement does not contain a playhead.
                confirmedPosition = nil
                pendingPosition = nil
                bufferedPosition = max(bufferedPosition,seconds)
            case .stop:stopped(id)
            default:return false
            }
            return true
        }
    }

    private func stopped(_ id:UUID) {
        let saved = confirmedPosition
        reset()
        lastStop = .init(session:id,position:saved)
    }
    private static let noReturnTime = "电视未返回可用的播放进度，已保留电视播放，请稍后重试"
    private static let unconfirmedTrack = "无法确认电视正在播放本次视频，已暂停控制。请等待连接恢复或断开控制后重新投屏"
    private static func readPosition(_ device:PlayerDLNADevice,on link:PlayerDLNAMonitorPolicy.Link?) async -> PlayerDLNAProtocol.Reply? {
        do { return try await PlayerDLNAExchange.send(.position,to:device,on:link) }
        catch let error as PlayerDLNAProtocol.Rejection where error.code == 401 || error.code == 602 {
            // UPnP Invalid Action / Optional Action Not Implemented.
            return PlayerDLNAProtocol.Reply()
        } catch { return nil }
    }
    private func replacement(on device:PlayerDLNADevice,session:UUID,ticket:UUID,
                             from prior:ReceiverTrack,to candidate:ReceiverTrack,
                             acknowledged:Bool) async -> ReceiverTrack.Replacement {
        for attempt in 0...1 {
            let info = await Self.readPosition(device,on:sessionLink)
            guard current(ticket),sessionID == session,self.device == device else { return .unconfirmed }
            let change = candidate.replacement(of:prior,uri:info?.trackURI,acknowledged:acknowledged)
            // Some TVs report the previous TrackURI for the first response.
            // Repeat only a read, never SetAVTransportURI, Play or Seek.
            if attempt == 1 || !acknowledged || info == nil || change == .adopt || change == .detach {
                return change
            }
            do { try await Task.sleep(for:.milliseconds(350)) } catch { return .unconfirmed }
            guard current(ticket),sessionID == session else { return .unconfirmed }
        }
        return .unconfirmed
    }
    private func inspectReceiver(_ device:PlayerDLNADevice,id:UUID,ticket:UUID,requireIdentity:Bool) async -> Bool {
        let info = await Self.readPosition(device,on:sessionLink)
        guard current(ticket),sessionID == id,self.device == device else { return false }
        switch acceptPosition(info) {
        case .same:return true
        case .legacy where !requireIdentity:
            // Old TVs without TrackURI can still accept manual controls.
            // Confirm the device itself before sending such a command.
            return await confirmReceiver(device,ticket:ticket,on:sessionLink)
        case .replaced:return false
        default:issue = Self.unconfirmedTrack; return false
        }
    }
    private func acceptPosition(_ info:PlayerDLNAProtocol.Reply?,heardTransport:Bool = false) -> ReceiverTrack.Proof {
        let proof = track?.observe(uri:info?.trackURI,received:info != nil) ?? .unavailable
        contact = .reading(proof,answered:heardTransport || info != nil)
        confirmedPosition = nil
        switch proof {
        case .replaced:
            reset()
            issue = "电视已切换播放内容，已断开本机控制"
        case .unavailable:
            canSeek = false
        case .same,.legacy:
            if let total = info?.duration,total.isFinite,total > 0 { duration = total }
            if let time = info?.position,time.isFinite,time >= 0 {
                position = duration > 0 ? min(time,duration) : time
                bufferedPosition = position
                if proof == .same {
                    confirmedPosition = ReceiverTrack.returnPosition(time,duration:duration)
                }
            }
            if proof == .same,issue == Self.unconfirmedTrack || issue == Self.replacementPending { issue = nil }
            if confirmedPosition != nil,issue == Self.noReturnTime { issue = nil }
        }
        return proof
    }
    private func cancelPolling() {
        pollID = UUID()
        poll?.cancel()
        poll = nil
    }
    private func beginPolling(delayFirst:Bool) {
        cancelPolling()
        guard !busy,let session = sessionID,let device else { return }
        let epoch = pollID
        poll = Task { @MainActor [weak self] in
            var delay = delayFirst
            while !Task.isCancelled {
                if delay {
                    let slow = self?.background == true
                    let interval = device.googleRoute == nil ? 1000 : GoogleCastPolicy.syncMS
                    do { try await Task.sleep(for:.milliseconds(slow ? 5000 : interval)) }
                    catch { return }
                }
                guard let self,self.validPoll(epoch,session) else { return }
                await self.refresh(device,epoch:epoch,session:session)
                delay = true
            }
        }
    }
    @discardableResult private func refreshGoogle(_ id:UUID) -> Bool {
        guard id == sessionID,device?.googleRoute != nil else { return false }
        guard let state = google.snapshot(id),state.active,state.sessionID == id else {
            reset()
            issue = "Google Cast 已断开或电视已换片，本机不再控制电视"
            return false
        }
        position = Double(state.positionMS)/1000
        duration = Double(state.durationMS)/1000
        confirmedPosition = state.buffering ? nil : ReceiverTrack.returnPosition(position,duration:duration)
        bufferedPosition = Double(state.bufferedMS)/1000
        isPlaying = state.playing
        isBuffering = state.buffering
        canSeek = state.canSeek && duration > 0 && !state.buffering
        return true
    }
    private func validPoll(_ epoch:UUID,_ session:UUID) -> Bool {
        !Task.isCancelled && !busy && pollID == epoch && sessionID == session
    }
    private func refresh(_ device:PlayerDLNADevice,epoch:UUID,session:UUID) async {
        if device.googleRoute != nil {
            guard validPoll(epoch,session) else { return }
            refreshGoogle(session)
            return
        }
        guard let link = sessionLink,link.status(PlayerDLNAExchange.routes(device)) != .changed else {
            reset()
            issue = Self.changedNetwork
            return
        }
        let transport = try? await PlayerDLNAExchange.send(.transport,to:device,on:link)
        guard validPoll(epoch,session) else { return }
        let info = await Self.readPosition(device,on:link)
        guard validPoll(epoch,session) else { return }
        guard link.status(PlayerDLNAExchange.routes(device)) != .changed else {
            reset()
            issue = Self.changedNetwork
            return
        }
        let proof = acceptPosition(info,heardTransport:transport != nil)
        guard proof != .replaced else { return }
        // validPoll and acceptPosition above refer to this exact session. Never
        // suspend between sampling it and retiring the corresponding relay.
        let now = Int64(ProcessInfo.processInfo.systemUptime * 1000)
        if let transport {
            failedAtReceiver = transport.failed
            if transport.failed {
                confirmedPosition = nil
                isPlaying = false
                isBuffering = false
                canSeek = false
                if issue == nil || issue == Self.missingStatus { issue = Self.receiverFailure }
                return
            }
            if issue == Self.receiverFailure { issue = nil }
        }
        let hasClock = info?.duration != nil || info?.position != nil
        // A real position reply naming the selected URI still proves the
        // receiver is present even when its clock fields are NOT_IMPLEMENTED.
        switch monitor.observe(transport?.state,hasPosition:hasClock || proof == .same,nowMS:now) {
        case .timeout:
            let wasRelaying = relaying
            reset()
            issue = wasRelaying ? "电视连接超时，已关闭本机中转" : "电视连接超时，已断开本机控制"
            return
        case .finished:
            reset()
            issue = "电视已结束本次播放"
            return
        case .missing:
            contact = .unreachable
            canSeek = false
            confirmedPosition = nil
            missed = min(3,missed + 1)
            if missed >= 3 {
                if relaying && !PlayerDLNALink.interfaces().contains(where: { link in
                    guard let host = device.location.host,let ip = PlayerDLNALink.parse(host) else { return false }
                    return link.contains(ip)
                }) {
                    reset()
                    issue = "局域网连接已变化，已关闭本机中转"
                    return
                }
                canSeek = false
                if issue == nil { issue = Self.missingStatus }
            }
            return
        case .live(let state):
            missed = 0
            if issue == Self.missingStatus { issue = nil }
            guard proof != .unavailable else {
                if issue == nil { issue = Self.unconfirmedTrack }
                return
            }
            switch state {
            case "PLAYING":isPlaying = true; isBuffering = false
            case "TRANSITIONING":isBuffering = true; confirmedPosition = nil
            case "STOPPED","PAUSED_PLAYBACK","PAUSED_RECORDING","NO_MEDIA_PRESENT":
                isPlaying = false
                isBuffering = false
                if state != "PAUSED_PLAYBACK" { confirmedPosition = nil }
            default:break
            }
        }
        canSeek = hasClock && duration > 0 && !isBuffering && !failedAtReceiver
    }
}
