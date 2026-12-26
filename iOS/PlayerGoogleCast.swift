// GPL-3.0 · BiliPai 697 CastOptionsProvider, GoogleCastRouteManager,
// GoogleCastPlugin and Media3CastPlaybackController. The optional Google
// Cast sender SDK is the iOS equivalent of Media3's remote player.
import Foundation
#if canImport(GoogleCast)
import GoogleCast
#endif

@MainActor final class PlayerGoogleCast {
    typealias Policy = GoogleCastPolicy
    static var linked:Bool {
        #if canImport(GoogleCast)
        true
        #else
        false
        #endif
    }

    #if canImport(GoogleCast)
    private var current:Policy.Session?
    private var target:PlayerDLNADevice?
    private var mediaID:Int?
    private var title = ""
    private var opening:UUID?
    private static var scan:UUID?

    private static var context:GCKCastContext {
        if !GCKCastContext.isSharedInstanceInitialized() {
            let criteria = GCKDiscoveryCriteria(applicationID:kGCKDefaultMediaReceiverApplicationID)
            let options = GCKCastOptions(discoveryCriteria:criteria)
            options.disableDiscoveryAutostart = true
            options.disableAnalyticsLogging = true
            options.stopReceiverApplicationWhenEndingSession = false
            options.physicalVolumeButtonsWillControlDeviceVolume = false
            GCKCastContext.setSharedInstanceWith(options)
        }
        return GCKCastContext.sharedInstance()
    }

    // These URL fields only bind the existing relay to the selected LAN
    // endpoint. No SSDP search, HTTP discovery or SOAP call is sent here.
    private static func receiver(_ device:GCKDevice) -> PlayerDLNADevice? {
        let address:String? = device.networkAddress.ipAddress
        guard let address,let ip = PlayerDLNALink.parse(address),
              PlayerDLNALink.interfaces().contains(where:{ $0.contains(ip) }),
              device.servicePort > 0,
              let endpoint = URL(string:"https://\(address):\(device.servicePort)/"),
              let route = Policy.route(id:device.uniqueID,name:device.friendlyName ?? "",
                  description:device.modelName,isDefaultOrBluetooth:false,supportsCast:true)
        else { return nil }
        return .init(name:route.name,model:route.description,location:endpoint,controlURL:endpoint,
                     serviceType:"Google Cast",googleRoute:route.id)
    }

    private static func devices(_ manager:GCKDiscoveryManager) -> [PlayerDLNADevice] {
        var found:[String:PlayerDLNADevice] = [:]
        var routes:[Policy.Route] = []
        for index in 0..<min(UInt(manager.deviceCount),128) {
            guard let item = receiver(manager.device(at:index)),let id = item.googleRoute,found[id] == nil else { continue }
            found[id] = item
            routes.append(.init(id:id,name:item.name,description:item.model))
        }
        return Policy.routes(routes).compactMap { found[$0.id] }
    }
    private static func matches(_ session:GCKSession,_ selected:PlayerDLNADevice) -> Bool {
        guard let device = receiver(session.device) else { return false }
        return device.googleRoute == selected.googleRoute && device.location == selected.location
    }
    private static func ms(_ seconds:Double) -> Int {
        seconds.isFinite && seconds > 0 && seconds <= 31_536_000 ? Int(seconds*1000) : 0
    }
    private static func tick() async throws {
        try await Task.sleep(for:.milliseconds(Policy.pollMS))
    }
    private static func completed(_ request:GCKRequest) async throws {
        let start = ProcessInfo.processInfo.systemUptime
        defer { if request.inProgress { request.cancel() } }
        while request.inProgress {
            let elapsed = ms(ProcessInfo.processInfo.systemUptime-start)
            guard Policy.waiting(ready:false,elapsedMS:elapsed) else { throw URLError(.timedOut) }
            try await tick()
        }
        try Task.checkCancellation()
        if request.error != nil { throw URLError(.cannotLoadFromNetwork) }
    }

    private func client(_ token:Policy.Session,for device:PlayerDLNADevice) -> GCKRemoteMediaClient? {
        let manager = Self.context.sessionManager
        guard let session = manager.currentCastSession,Self.matches(session,device),
              token.matches(routeID:session.device.uniqueID,remoteID:session.sessionID ?? "",
                            connected:manager.hasConnectedCastSession()) else { return nil }
        return session.remoteMediaClient
    }

    private func loadRequest(_ input:Policy.Request) -> GCKMediaLoadRequestData {
        let metadata = GCKMediaMetadata(metadataType:.generic)
        metadata.setString(input.title,forKey:kGCKMetadataKeyTitle)
        if let subtitle = input.subtitle {
            metadata.setString(subtitle,forKey:kGCKMetadataKeySubtitle)
            metadata.setString(subtitle,forKey:kGCKMetadataKeyArtist)
        }
        let media = GCKMediaInformationBuilder(contentURL:input.url)
        media.streamType = .buffered
        media.contentType = input.contentType
        media.metadata = metadata
        let load = GCKMediaLoadRequestDataBuilder()
        load.mediaInformation = media.build()
        load.autoplay = NSNumber(value:input.autoplay)
        load.startTime = Double(input.startMS)/1000
        return load.build()
    }
    #endif

    static func discover(_ changed:@MainActor ([PlayerDLNADevice]) -> Void) async throws {
        #if canImport(GoogleCast)
        try Task.checkCancellation()
        let ticket = UUID()
        scan = ticket
        let manager = context.discoveryManager
        manager.startDiscovery()
        defer {
            if scan == ticket { manager.stopDiscovery(); scan = nil }
        }
        let deadline = ContinuousClock.now.advanced(by:.milliseconds(Policy.scanMS))
        var last:[PlayerDLNADevice] = []
        repeat {
            try Task.checkCancellation()
            guard scan == ticket else { throw CancellationError() }
            let rows = devices(manager)
            if rows != last { changed(rows); last = rows }
            try await Task.sleep(for:.milliseconds(300))
        } while ContinuousClock.now < deadline
        #else
        throw URLError(.unsupportedURL)
        #endif
    }

    func load(_ input:Policy.Request,on device:PlayerDLNADevice,replacing expected:UUID?) async throws -> UUID {
        #if canImport(GoogleCast)
        try Task.checkCancellation()
        guard let route = device.googleRoute,current?.id == expected,opening == nil else { throw CancellationError() }
        let manager = Self.context.sessionManager
        let ticket = UUID()
        var opened = false
        var success = false
        opening = ticket
        defer {
            if opening == ticket {
                opening = nil
                if opened && !success,let session = manager.currentCastSession,
                   Self.matches(session,device) { _ = manager.endSessionAndStopCasting(false) }
            }
        }
        if let current {
            guard let client = client(current,for:device),let mediaID,client.mediaStatus?.mediaSessionID == mediaID else {
                throw URLError(.networkConnectionLost)
            }
        } else {
            let discovery = Self.context.discoveryManager
            // Refresh the selected identity if the SDK discarded its scan cache.
            discovery.startDiscovery()
            defer { if Self.scan == nil { discovery.stopDiscovery() } }
            let limit = ContinuousClock.now.advanced(by:.milliseconds(Policy.scanMS))
            while discovery.device(withUniqueID:route) == nil,ContinuousClock.now < limit {
                guard opening == ticket else { throw CancellationError() }
                try await Self.tick()
            }
            guard opening == ticket,let target = discovery.device(withUniqueID:route),
                  Self.receiver(target) == device,manager.currentSession == nil,
                  manager.startSession(with:target) else { throw URLError(.cannotConnectToHost) }
            opened = true
        }
        let start = ProcessInfo.processInfo.systemUptime
        while !manager.hasConnectedCastSession() || manager.currentCastSession?.remoteMediaClient == nil {
            guard opening == ticket,Policy.waiting(ready:false,elapsedMS:Self.ms(ProcessInfo.processInfo.systemUptime-start))
            else { throw URLError(.timedOut) }
            try await Self.tick()
        }
        try Task.checkCancellation()
        guard opening == ticket,let remote = manager.currentCastSession,Self.matches(remote,device),
              let remoteID = remote.sessionID,!remoteID.isEmpty else { throw URLError(.networkConnectionLost) }
        let token = Policy.Session(routeID:route,remoteID:remoteID)
        guard let client = client(token,for:device) else { throw URLError(.networkConnectionLost) }
        if let current {
            guard current.remoteID == remoteID,let mediaID,client.mediaStatus?.mediaSessionID == mediaID else {
                throw URLError(.networkConnectionLost)
            }
        }
        try await Self.completed(client.loadMedia(with:loadRequest(input)))
        let deadline = ContinuousClock.now.advanced(by:.milliseconds(Policy.timeoutMS))
        while opening == ticket,ContinuousClock.now < deadline {
            try Task.checkCancellation()
            guard let fresh = self.client(token,for:device) else { throw URLError(.networkConnectionLost) }
            if let status = fresh.mediaStatus,let info = status.mediaInformation,
               status.mediaSessionID != mediaID,status.mediaSessionID > 0,
               info.contentURL == input.url || info.contentID == input.url.absoluteString {
                self.target = device
                self.current = token
                self.mediaID = status.mediaSessionID
                self.title = input.title
                success = true
                return token.id
            }
            try await Self.tick()
        }
        throw URLError(.timedOut)
        #else
        throw URLError(.unsupportedURL)
        #endif
    }

    func snapshot(_ id:UUID) -> Policy.State? {
        #if canImport(GoogleCast)
        guard let token = current,token.id == id,let target,let mediaID,
              let client = client(token,for:target),let status = client.mediaStatus,status.mediaSessionID == mediaID,
              let info = status.mediaInformation else { return nil }
        let phase:Policy.Phase
        switch status.playerState {
        case .playing,.paused:phase = .ready
        case .buffering,.loading:phase = .buffering
        case .idle:phase = .idle
        default:return nil
        }
        let position = Self.ms(client.approximateStreamPosition())
        let duration = Self.ms(info.streamDuration)
        return Policy.state(session:token,routeID:token.routeID,remoteID:token.remoteID,
            connected:true,hasItem:phase != .idle,phase:phase,playing:status.playerState == .playing,
            positionMS:position,durationMS:duration,bufferedMS:position,seekable:duration > 0,
            deviceLabel:target.name,title:title)
        #else
        return nil
        #endif
    }

    func send(_ command:Policy.Command,id:UUID) async throws {
        #if canImport(GoogleCast)
        try Task.checkCancellation()
        guard let token = current,let target,let mediaID,let client = client(token,for:target),
              client.mediaStatus?.mediaSessionID == mediaID,
              let action = Policy.command(command,session:token,expected:id,routeID:token.routeID,
                                           remoteID:token.remoteID,connected:true) else { throw URLError(.networkConnectionLost) }
        let request:GCKRequest
        switch action {
        case .play:request = client.play()
        case .pause:request = client.pause()
        case .stop:request = client.stop()
        case .seek(let ms):
            let seek = GCKMediaSeekOptions()
            seek.interval = Double(ms)/1000
            seek.relative = false
            request = client.seek(with:seek)
        }
        try await Self.completed(request)
        guard current == token,action == .stop || snapshot(id)?.active == true else { throw CancellationError() }
        #else
        throw URLError(.unsupportedURL)
        #endif
    }

    func disconnect() {
        #if canImport(GoogleCast)
        // A pending initial load is cancelled by the owning task. Its defer
        // releases only the SDK session that it started.
        if let token = current,let target,client(token,for:target) != nil {
            _ = Self.context.sessionManager.endSessionAndStopCasting(false)
        }
        current = nil
        target = nil
        mediaID = nil
        title = ""
        #endif
    }
}
