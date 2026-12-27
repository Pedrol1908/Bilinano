// GPL-3.0 · SsdpCastClient, DlnaCastPlugin and CastPluginApi.
import Foundation
import Observation
import CryptoKit

// Keep SOAP off the account's Service session. Discovery pins the address
// of the description and the control endpoint to the same LAN IPv4 host.
private enum PlayerDLNAExchange {
    static func send(_ action:PlayerDLNAProtocol.Action,to device:PlayerDLNADevice,
                     relay:PlayerCastRelay? = nil) async throws
        -> PlayerDLNAProtocol.Reply {
        try Task.checkCancellation()
        guard device.googleRoute == nil,let host = device.location.host,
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
        return try PlayerDLNAProtocol.response(bytes,action:action,device:device)
    }
}

@MainActor @Observable final class PlayerDLNAController {
    private(set) var sessionID:UUID?
    private(set) var device:PlayerDLNADevice?
    private(set) var title = ""
    private(set) var relaying = false
    @ObservationIgnored private let google = PlayerGoogleCast()
    @ObservationIgnored private var relay:PlayerCastRelay?
    private(set) var busy = false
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
    private(set) var acceptedRequest:UUID?
    @ObservationIgnored private var track:Data?
    @ObservationIgnored private var lastRead:TimeInterval?
    private static let missingStatus = "暂时无法获取电视状态，请确认两端仍在同一局域网"

    private static let receiverFailure = "电视报告播放错误，请检查设备是否支持当前线路，或重新投送"
    private func failure(_ error:Error,for action:PlayerDLNAProtocol.Action,or fallback:String) -> String {
        (error as? PlayerDLNAProtocol.Rejection)?.message(for:action) ?? fallback
    }
    // A previous renderer might be playing something started by somebody
    // else. Do not pause it without a fresh, matching TrackURI.
    private func pausePrevious(_ device:PlayerDLNADevice,track:Data?,ticket:UUID,
                               session:UUID,permitted:@MainActor () -> Bool) async -> Bool {
        guard let track,current(ticket),permitted(),sessionID == session,self.device == device else { return false }
        do {
            let info = try await PlayerDLNAExchange.send(.position,to:device)
            guard current(ticket),permitted(),sessionID == session,self.device == device,
                  let raw = info.trackURI,let url = URL(string:raw),Self.fingerprint(url) == track else { return false }
            _ = try await PlayerDLNAExchange.send(.pause,to:device)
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
        defer { if let relay,self.relay !== relay { relay.stop() } }
        guard !busy,!Task.isCancelled,permitted() else { return false }
        let old = self.device
        if let previous {
            guard active,sessionID == previous,let old else { return false }
            if moving {
                guard device.googleRoute == nil,old.googleRoute == nil,
                      old.controlURL != device.controlURL,old.location != device.location else { return false }
            } else if old != device { return false }
        } else if active || moving { issue = "请先停止当前投屏或断开控制"; return false }
        guard relay?.allows(url,for:device) ?? PlayerDLNAProtocol.validMedia(url),
              let identity = Self.fingerprint(url) else {
            issue = "此播放地址不适合直接投屏"
            return false
        }
        let label = title.trimmed.or("BiliPai Video")
        let initial = start.isFinite && start > 0 && start <= 31_536_000 ? start : 0
        return await run { [self] ticket in
            guard permitted() else { return false }
            let setURL = PlayerDLNAProtocol.Action.setURL(url,label,creator)
            do {
                if device.googleRoute != nil {
                    let request = GoogleCastPolicy.Request(url:url,title:label,creator:creator,
                        contentType:relay?.contentType ?? "video/mp4",startMS:Int(initial*1000),autoplay:autoplay)
                    let session = try await google.load(request,on:device,replacing:previous)
                    guard current(ticket) else { google.disconnect(); return false }
                    self.relay?.stop()
                    self.relay = relay
                    self.relaying = relay != nil
                    self.device = device
                    self.title = request.title
                    self.sessionID = session
                    self.acceptedRequest = requestID
                    self.track = identity
                    pendingPosition = nil
                    confirmedPosition = nil
                    failedAtReceiver = false
                    missed = 0
                    lastRead = nil
                    return refreshGoogle(session)
                }
                _ = try await PlayerDLNAExchange.send(setURL,to:device,relay:relay)
            } catch {
                if current(ticket) {
                    issue = failure(error,for:setURL,or:"未能确认电视已接收视频，请检查设备及本地网络权限")
                }
                return false
            }
            guard current(ticket) else { return false }
            var positioned = false
            if moving,let previous,let old {
                // Keep the old session and relay usable until the replacement
                // has accepted the requested state. Never retry a lost Play.
                guard sessionID == previous,self.device == old,permitted() else { return false }
                if autoplay {
                    do { _ = try await PlayerDLNAExchange.send(.play,to:device) }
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
                        _ = try await PlayerDLNAExchange.send(.seek(initial),to:device)
                        positioned = true
                    } catch {
                        guard current(ticket) else { return false }
                        issue = failure(error,for:.seek(initial),or:"新电视已接收视频，但未能跳到原播放位置")
                    }
                    guard current(ticket),sessionID == previous,permitted() else { return false }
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
            self.relay?.stop()
            self.relay = relay
            self.relaying = relay != nil
            isPlaying = moving && autoplay
            isBuffering = false
            pendingPosition = !positioned && initial >= 1 ? initial.rounded(.down) : nil
            confirmedPosition = positioned ? initial.rounded(.down) : nil
            failedAtReceiver = false
            duration = 0
            position = confirmedPosition ?? 0
            bufferedPosition = position
            canSeek = false
            missed = 0
            lastRead = nil
            self.device = device
            self.title = label
            sessionID = UUID()
            acceptedRequest = requestID
            monitor = PlayerDLNAMonitorPolicy()
            track = identity
            if autoplay && !moving {
                guard permitted() else { return false }
                do {
                    _ = try await PlayerDLNAExchange.send(.play,to:device)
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
                    _ = try await PlayerDLNAExchange.send(.seek(initial),to:device)
                    guard current(ticket) else { return false }
                    position = initial.rounded(.down)
                    confirmedPosition = position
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
    @discardableResult func stop(_ id:UUID) async -> Bool { await control(.stop,id:id) }
    @discardableResult
    func seek(_ seconds:Double,session id:UUID) async -> Bool {
        guard id == sessionID,!busy,canSeek,seconds.isFinite,duration > 0 else { return false }
        return await control(.seek(min(duration,max(0,seconds)).rounded(.down)),id:id)
    }

    // Called on privacy lock, account changes, permission revocation or when
    // the user chooses to leave the TV playing and detach local controls.
    func disconnect() {
        commandID = UUID()
        command?.cancel()
        command = nil
        busy = false
        reset()
        issue = nil
    }
    func setBackground(_ value:Bool) {
        guard background != value else { return }
        background = value
        if active && !busy { beginPolling(delayFirst:value) }
    }
    private func reset() {
        cancelPolling()
        google.disconnect()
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
        device = nil
        title = ""
        track = nil
        lastRead = nil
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
        },onCancel:{ work.cancel() })
        guard ticket == commandID else { return false }
        command = nil
        busy = false
        if active { beginPolling(delayFirst:background) }
        return success && !Task.isCancelled
    }
    private func control(_ action:PlayerDLNAProtocol.Action,id:UUID) async -> Bool {
        guard sessionID == id,let device,!busy else { return false }
        return await run { [self] ticket in
            guard current(ticket),sessionID == id else { return false }
            if device.googleRoute != nil {
                let command:GoogleCastPolicy.Command
                switch action {
                case .play:command = .play
                case .pause:command = .pause
                case .stop:command = .stop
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
            // After suspension check for playback replaced at the TV before
            // acting. Older receivers may not implement GetPositionInfo.
            if let lastRead,ProcessInfo.processInfo.systemUptime - lastRead > 3 {
                let info = try? await PlayerDLNAExchange.send(.position,to:device)
                guard current(ticket),sessionID == id,matches(info) else { return false }
            }
            do {
                _ = try await PlayerDLNAExchange.send(action,to:device)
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
                confirmedPosition = seconds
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
    private static func fingerprint(_ url:URL) -> Data? {
        guard let host = url.host?.lowercased(),let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else { return nil }
        // Ignore refreshed query signatures and never save playback URLs.
        return Data(SHA256.hash(data:Data((host + "\n" + url.path).utf8)))
    }
    private func matches(_ response:PlayerDLNAProtocol.Reply?) -> Bool {
        if let raw = response?.trackURI,let url = URL(string:raw),
           let identity = Self.fingerprint(url),let track,track != identity {
            reset()
            issue = "电视已切换播放内容，已断开本机控制"
            return false
        }
        return true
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
        if state.durationMS > 0 { confirmedPosition = position }
        duration = Double(state.durationMS)/1000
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
        let transport = try? await PlayerDLNAExchange.send(.transport,to:device)
        guard validPoll(epoch,session) else { return }
        let info = try? await PlayerDLNAExchange.send(.position,to:device)
        guard validPoll(epoch,session),matches(info) else { return }
        // validPoll and matches above refer to this exact session. Never
        // suspend between sampling it and retiring the corresponding relay.
        let now = Int64(ProcessInfo.processInfo.systemUptime * 1000)
        if let transport {
            failedAtReceiver = transport.failed
            if transport.failed {
                isPlaying = false
                isBuffering = false
                canSeek = false
                if issue == nil || issue == Self.missingStatus { issue = Self.receiverFailure }
                return
            }
            if issue == Self.receiverFailure { issue = nil }
        }
        switch monitor.observe(transport?.state,hasPosition:info != nil,nowMS:now) {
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
            switch state {
            case "PLAYING":isPlaying = true; isBuffering = false
            case "TRANSITIONING":isBuffering = true
            case "STOPPED","PAUSED_PLAYBACK","PAUSED_RECORDING","NO_MEDIA_PRESENT":
                isPlaying = false
                isBuffering = false
            default:break
            }
        }
        if let info {
            lastRead = ProcessInfo.processInfo.systemUptime
            if let total = info.duration,total.isFinite,total > 0 { duration = total }
            if let time = info.position,time.isFinite,time >= 0 {
                position = duration > 0 ? min(time,duration) : time
                confirmedPosition = position
                bufferedPosition = position
            }
            canSeek = duration > 0 && !isBuffering && !failedAtReceiver
        }
    }
}
