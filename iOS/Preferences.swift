// GPL-3.0 · SettingsShareModels, SettingsSharePolicy, SpacePrivacyPolicy and WebDavBackupPolicy.
import Foundation

enum PrivacyFields {
    static func read(_ data: Wire) -> [String:Bool] {
        var values: [String:Bool] = [:]
        for (key,_,flip) in Pai.privacy {
            guard let n = Int(data[key].text), n == 0 || n == 1 else { continue }
            values[key] = (n == 1) != flip
        }
        return values
    }
    static func changed(_ draft:[String:Bool], original:[String:Bool]) -> [String:String] {
        var fields: [String:String] = [:]
        for (key,_,flip) in Pai.privacy {
            if let before = original[key],let after = draft[key],before != after {
                fields[key] = after != flip ? "1" : "0"
            }
        }
        return fields
    }
}

enum ConfigProfile {
    static let sections = [
        "appearance":["glass","coverRatio","style","tint","compactColumns","wideColumns","tallColumns","reduceMotion"],
        "playback":["storyDirectPortrait","storyOnlyVertical","storyVerticalRatio","quality",PlaybackQualityMode.mobileKey,PlaybackQualityMode.autoKey,PlaybackQualityMode.segmentKey,PlaybackQualityMode.saverKey,PlaybackCDNPreference.key,"firstCodec","secondCodec","defaultAudio","autoplay",BluetoothPlaybackResume.key,MediaButtonMode.key,PlayerRouteAudioPolicy.key,StereoPCM.Mode.monoKey,StereoPCM.Mode.normalizeKey,PlaybackSoundPreset.key,PlayerEnhancement.key,PlayerEnhancement.pluginKey,"weakPlaybackPrompt",PlaybackIssuePolicy.key,QualitySwitchFailure.enabledKey,QualitySwitchFailure.onceKey,"listenVideoAutoResume",ListenOrderPolicy.rememberKey,"skipOpEd","completionChoice","continueParts","continueList","prefetchVideo","showOnlineCount","videoDetailShowOwnerFollow",VideoPreviewDrag.key,"videoInfoDefaultExpanded","videoDetailBGM","video_argue_msg_shown","playerGlass","videoAmbient","videoAmbientStrength","videoAmbientSaving",OfficialVibration.master,OfficialVibration.enabled,"screenDrags","collectionSwipeSwitchEnabled","centerSwipeToFullscreenEnabled","portraitSwipeToFullscreenEnabled","portraitSwipeDownMinimizeEnabled","fullscreenGestureReverse","videoPageStoryEnabled","holdToSpeed","holdRate","holdSlide","holdLock","holdFeedback",SpeedHint.hiddenKey,SpeedHint.scaleKey,SpeedHint.alphaKey,SpeedLockGuide.closeKey,SpeedLockGuide.shownKey,"initialRate","rememberRate","rateOptions","fixedSwipeSeconds","doubleTapSeek","fullFrame","rememberFrame","twoFingerChapter","remember",PlaybackResumeNoticePolicy.key,"keyboardControls","playerKeyboardOverrides","gamepad",PlayerPadConfig.key,PlayerPadPolicy.stepKey,"jumpSeconds","doubleTapForwardSeconds","doubleTapBackwardSeconds","chapterPosition",ChapterBar.persistentKey,"speedGesture","pointerControl","wideSidePanel","tabletCommentPanelWidth","tabletCommentsFirst","videoFreeDragReturn","paiSurface","playerFineScrub","playerRelativeDrag","playerSnap","playerHeat","jumpSuggestion","playerShowShots","playerFilmstrip","phoneExpansion",PlayerRotation.enabledKey,PlayerRotation.holdKey,PlayerRotation.sensitivityKey,"landscapeBackShowsComments",FullscreenMenu.key,"hideCenterPlayback","bottomProgressBehavior","playerControlsTimeout","playerCollapseMode","pauseOnPlayerCollapse","miniPlayerMode","backgroundPlaybackEnabled","stopPlaybackOnExit",PlaybackAudioFocus.key,AudioBarPolicy.enabledKey,AudioBarPolicy.opensAudioKey,AudioBarPolicy.closeKey,BpxControl.Study.key,BpxControl.Study.skipKey,BpxControl.Study.rateKey,"nextVideoPrompt",RelatedVisibility.key,"playerDrawerHint","continueRelated"] + PlayerHeaderItem.allCases.map(\.rawValue)
            + FullscreenActionCountPolicy.allCases.map(\.rawValue)
            + [PlaybackBandwidthPolicy.presetKey,PlaybackBandwidthPolicy.scopeKey,PlaybackBandwidthPolicy.capacityKey,
               PlaybackParallelPolicy.modeKey,PlaybackParallelPolicy.poolKey,
               PlaybackParallelPolicy.capKey,PlaybackParallelPolicy.cellularKey,OfflinePlaylistGesturePolicy.key,
               InlineTheater.buttonKey,InlineTheater.phoneKey,InlineTheater.tabletKey,PortraitMenu.key,SpeedHint.styleKey],
        "subtitles":[CaptionPlacementPolicy.lockKey,CaptionPlacementPolicy.normalKey,CaptionPlacementPolicy.portraitKey,"captionAuto","captionBig","captionScale","captionFullScale","captionOpacity","captionPadding","captionBottom","captionWeight","captionStroke","captionTop","captionYellow","captionWords",CaptionPalette.textKey,CaptionPalette.strokeKey],
        "danmaku":["danmaku","opacity","dmTop","dmBottom","dmScroll","dmColor","dmScale","dmFontWeight","dmDuration","dmArea",
            "dmTextColor","dmStrokeWidth","dmDarkBgAdaptiveStroke","dmLineHeight","liveDanmaku",LiveBulletProfiles.key,
            "dmMerge","dmWindow","dmCount","dmSuppress","dmWeight","dmAdvanced","dmInteractiveCommands","dmOffset","dmTap","dmHotBar",
            "dmSpeed","dmStaticDuration","dmFixedVelocity","dmStaticToScroll","dmRefreshMode","dmPortraitArea","dmOfficialMask"],
        "comments":["commentPreviewVisible","commentPreviewLimit","subReplyPreviewLikesEnabled","subReplyThreadedEnabled","showVideoDetailCommentCount","videoBackToTop","commentIpLocationEnabled","commentSexEnabled",VideoCommentPolicy.MainOrder.preference],
        "navigation":["channels","tabActivity","tabHistory","tabListen","shrinkTab"]]
    static let allowed = Set(sections.values.flatMap { $0 })
    private static let ranges: [String:ClosedRange<Double>] = ["storyVerticalRatio":0.8...1.5,"style":0...2,"coverRatio":0...2,"fullFrame":0...4,"completionChoice":0...4,"chapterPosition":0...2,"tabletCommentPanelWidth":0...3,"speedGesture":0...2,"holdSlide":0...2,"fixedSwipeSeconds":0...600,"jumpSeconds":5...60,PlayerPadPolicy.stepKey:3...60,"compactColumns":0...4,
        "captionAuto":0...4,"captionScale":0.5...2.5,"captionFullScale":0.5...2.5,"captionOpacity":0...1,"captionPadding":0...100,"captionBottom":0...200,"captionWeight":1...9,"captionStroke":0...5,
        "wideColumns":0...7,"tallColumns":0...6,"opacity":0.2...1,"dmScale":0.6...2,"dmDuration":1...50,"dmStaticDuration":1...50,"dmSpeed":0.5...3,"dmArea":0.2...1,
        "commentPreviewLimit":1...10,"dmWindow":1...15,"dmCount":2...10,"dmSuppress":0...20,"dmWeight":0...11,"dmOffset":-60...60]
    static func make(_ defaults: UserDefaults = .standard) throws -> Data {
        var groups: [String:[String:Any]] = [:]
        for (section,keys) in sections {
            var values: [String:Any] = [:]
            for key in keys { values[key] = defaults.object(forKey:key) }
            if section == "playback" {
                values.merge(PlaybackExitBehavior.read(defaults).settings) { _,fresh in fresh }
                // Persist the actual defaults too. Restoring a fresh profile
                // should turn off a prior device's metered-network grant.
                let parallel = PlaybackParallelPolicy.Config.read(defaults)
                values[PlaybackParallelPolicy.modeKey] = parallel.mode.rawValue
                values[PlaybackParallelPolicy.poolKey] = parallel.pool.rawValue
                values[PlaybackParallelPolicy.capKey] = parallel.preset
                values[PlaybackParallelPolicy.cellularKey] = parallel.cellular
                values[OfflinePlaylistGesturePolicy.key] = defaults.object(forKey:OfflinePlaylistGesturePolicy.key) as? Bool ?? true
            } else if section == "comments" {
                let key = VideoCommentPolicy.MainOrder.preference
                values[key] = VideoCommentPolicy.MainOrder(preferred:defaults.integer(forKey:key)).rawValue
            }
            groups[section] = values
        }
        let root: [String:Any] = ["app":"BiliPai","schemaVersion":1,"profileName":"BiliPai iOS",
            "appVersion":Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "",
            "exportedAtIso":Date.now.ISO8601Format(),"sections":groups]
        return try JSONSerialization.data(withJSONObject:root,options:[.prettyPrinted,.sortedKeys])
    }
    static func inspect(_ data: Data) throws -> [String:Any] {
        guard data.count <= 128000 else { throw Failure("配置文件过大") }
        let root = try Wire(data:data)
        guard root["app"].text == "BiliPai",root["schemaVersion"].int == 1 else { throw Failure("不支持的配置格式") }
        var values: [String:Any] = [:]
        for (section,keys) in sections {
            let group = root["sections"][section]
            for key in keys {
                let source = section == "danmaku" ? DanmakuContrast.preference(key,exists:{ group[$0].exists }) : key
                guard group[source].exists else { continue }
                let raw = group[source]
                if key == LiveBulletProfiles.key {
                    if let text = group.valueMap?[key] as? String,let profiles = LiveBulletProfiles(rawValue:text) {
                        values[key] = profiles.rawValue
                    }
                } else if key == "dmLineHeight" {
                    if let height = Double(raw.text),height.isFinite { values[key] = min(3,max(1,height)) }
                } else if key == "dmTextColor" {
                    if let n = Int(raw.text),let value = DanmakuContrast.normalize(n) { values[key] = value }
                } else if key == "dmStrokeWidth" {
                    if let n = Double(raw.text),n.isFinite { values[key] = DanmakuContrast.width(n) }
                } else if key == PlayerPadConfig.key {
                    if let stored = group.valueMap?[key] as? String,let binding = PlayerPadConfig(stored) {
                        values[key] = binding.encoded
                    }
                } else if key == PlayerKeyMap.preference {
                    if let stored = group.valueMap?[key] as? String,let binding = PlayerKeyMap(stored) {
                        values[key] = binding.encoded
                    }
                } else if key == CaptionPlacementPolicy.normalKey || key == CaptionPlacementPolicy.portraitKey {
                    if let offset = Double(raw.text),offset.isFinite,(-0.30...0.30).contains(offset) {
                        values[key] = offset
                    }
                } else if key == CaptionPalette.textKey || key == CaptionPalette.strokeKey {
                    if let text = group.valueMap?[key] as? String,let rgb = CaptionPalette.parse(text) {
                        values[key] = CaptionPalette.hex(rgb)
                    }
                } else if key == "channels" {
                    values[key] = HomeSection.resolve(raw.text).map(\.rawValue).joined(separator:",")
                } else if key == "firstCodec" || key == "secondCodec" {
                    if let codec = VideoCodec(rawValue:raw.text) { values[key] = codec.rawValue }
                } else if key == "rateOptions" {
                    let rows = raw.text.split(separator:",",omittingEmptySubsequences:false)
                    guard !rows.isEmpty,rows.allSatisfy({ RateChoices.parse(String($0)) != nil }) else { continue }
                    values[key] = RateChoices.encode(RateChoices.list(raw.text))
                } else if key == SpeedHint.scaleKey || key == SpeedHint.alphaKey {
                    let range = key == SpeedHint.scaleKey ? SpeedHint.sizes : SpeedHint.alphas
                    if let value = Double(raw.text),value.isFinite,range.contains(value) { values[key] = value }
                } else if key == "holdRate" || key == "initialRate" {
                    if let n = RateChoices.parse(raw.text),key != "holdRate" || n >= 1 { values[key] = Double((n*100).rounded())/100 }
                } else if key == "defaultAudio" {
                    if Pai.audioQuality[raw.int] != nil || [Pai.autoAudio,Pai.followLastAudio].contains(raw.int) { values[key] = raw.int }
                } else if key == PlayerEnhancement.key {
                    if let text = group.valueMap?[key] as? String,let config = PlayerEnhancement.read(text) {
                        values[key] = config.encoded
                    }
                } else if key == PlaybackCDNPreference.key {
                    if PlaybackCDNPreference.choices.contains(where:{ $0.id == raw.text }) { values[key] = raw.text }
                } else if key == PlaybackSoundPreset.key {
                    if let preset = PlaybackSoundPreset(rawValue:raw.text) { values[key] = preset.rawValue }
                } else if key == MediaButtonMode.key {
                    if let mode = MediaButtonMode(rawValue:raw.text) { values[key] = mode.rawValue }
                } else if key == PortraitMenu.key {
                    if let text = group.valueMap?[key] as? String,let value = PortraitMenu.read(text) {
                        values[key] = value.encoded
                    }
                } else if key == SpeedHint.styleKey {
                    if SpeedHint.Style(rawValue:raw.text) != nil { values[key] = raw.text }
                } else if key == FullscreenMenu.key {
                    if let text = group.valueMap?[key] as? String,let value = FullscreenMenu.read(text) {
                        values[key] = value.encoded
                    }
                } else if key == "bottomProgressBehavior" {
                    if let n = Int(raw.text),PlayerSurfacePolicy.BottomProgress(rawValue:n) != nil { values[key] = n }
                } else if key == "doubleTapForwardSeconds" || key == "doubleTapBackwardSeconds" {
                    if let n = Int(raw.text),n == 0 || PlayerTap.choices.contains(n) { values[key] = n }
                } else if let accepted = ["miniPlayerMode":[0,1,2,3],"phoneExpansion":[0,1,2,3],PlayerRotation.sensitivityKey:[0,1,2],"nextVideoPrompt":[0,1,2],
                            "videoAmbientStrength":[0,1,2],"dmRefreshMode":[0,1,2],"dmPortraitArea":[0,1,2],"dmFontWeight":Array(1...9),"playerControlsTimeout":[-1,0,8,15,30],"playerCollapseMode":Array(0...8)][key] {
                    if let n = Int(raw.text),accepted.contains(n) { values[key] = n }
                } else if key == PlaybackBandwidthPolicy.presetKey {
                    if let n = Int(raw.text),[-1,0,200,500,1024,2048].contains(n) { values[key] = n }
                } else if key == PlaybackBandwidthPolicy.scopeKey {
                    if let n = Int(raw.text),(0...2).contains(n) { values[key] = n }
                } else if key == PlaybackBandwidthPolicy.capacityKey {
                    if let n = Int(raw.text),[128,256,512,1024].contains(n) { values[key] = n }
                } else if key == PlaybackParallelPolicy.modeKey {
                    if let text = group.valueMap?[key] as? String,let mode = PlaybackParallelPolicy.Mode(rawValue:text) {
                        values[key] = mode.rawValue
                    }
                } else if key == PlaybackParallelPolicy.poolKey {
                    // No custom host list or URL is portable between players.
                    if let text = group.valueMap?[key] as? String,let pool = PlaybackParallelPolicy.Pool(rawValue:text) {
                        values[key] = pool.rawValue
                    }
                } else if key == PlaybackParallelPolicy.capKey {
                    // JSON false must never select the numeric auto preset (0).
                    if let number = group.valueMap?[key] as? NSNumber,CFGetTypeID(number) != CFBooleanGetTypeID(),
                       let n = Int(number.stringValue),PlaybackParallelPolicy.caps.contains(n) { values[key] = n }
                } else if key == VideoCommentPolicy.MainOrder.preference {
                    if let number = group.valueMap?[key] as? NSNumber,CFGetTypeID(number) != CFBooleanGetTypeID(),
                       let value = Int(number.stringValue),VideoCommentPolicy.MainOrder(rawValue:value) != nil {
                        values[key] = value
                    }
                } else if key == PlaybackParallelPolicy.cellularKey || key == OfflinePlaylistGesturePolicy.key {
                    if let flag = group.valueMap?[key] as? NSNumber,CFGetTypeID(flag) == CFBooleanGetTypeID() {
                        values[key] = flag.boolValue
                    }
                } else if key == PlaybackQualityMode.saverKey {
                    if let n = Int(raw.text),PlaybackQualityMode.Saver(rawValue:n) != nil { values[key] = n }
                } else if key == "quality" || key == PlaybackQualityMode.mobileKey {
                    if Pai.quality[raw.int] != nil { values[key] = raw.int }
                } else if key == "tint" {
                    if [Pai.BiliPink,Pai.iOSSystemBlue,Pai.iOSPurple].contains(raw.int) { values[key] = raw.int }
                } else if let range = ranges[key] {
                    guard let n = Double(raw.text),range.contains(n) else { continue }
                    if ["storyVerticalRatio","opacity","dmScale","dmDuration","dmStaticDuration","dmSpeed","dmArea","dmOffset","captionScale","captionFullScale","captionOpacity","captionStroke"].contains(key) { values[key] = n }
                    else { values[key] = Int(n) }
                } else if ["0","1","true","false"].contains(raw.text) { values[key] = raw.yes }
            }
        }
        if let first = values["firstCodec"] as? String, first == values["secondCodec"] as? String {
            values["secondCodec"] = first == VideoCodec.avc.rawValue ? VideoCodec.hevc.rawValue : VideoCodec.avc.rawValue
        }
        if let yellow = values["captionYellow"] as? Bool {
            let subtitles = root["sections"]["subtitles"]
            // Importing a pre-color backup over an already customized phone
            // should restore the previous white/yellow on black appearance.
            if !subtitles[CaptionPalette.textKey].exists {
                values[CaptionPalette.textKey] = CaptionPalette.hex(yellow ? 0xFFFF00 : 0xFFFFFF)
            }
            if !subtitles[CaptionPalette.strokeKey].exists { values[CaptionPalette.strokeKey] = "#000000" }
        }
        PlaybackExitBehavior.completeProfile(&values)
        guard !values.isEmpty else { throw Failure("没有可导入的 iOS 配置项") }
        return values
    }
    static func apply(_ values: [String:Any]) {
        for (key,value) in values where allowed.contains(key) { UserDefaults.standard.set(value,forKey:key) }
        if let once = values[QualitySwitchFailure.onceKey] as? Bool { QualitySwitchFailure.setOnce(once) }
        if values["rateOptions"] != nil || values["initialRate"] != nil { RateChoices.reconcile() }
    }
}

struct DAV: Sendable {
    let root: URL
    let auth: String
    init(address:String,username:String,password:String) throws {
        guard let url = URL(string:address.trimmed), url.scheme == "https", url.host?.isEmpty == false,
              url.query == nil, url.fragment == nil, url.user == nil, url.password == nil,
              !username.trimmed.isEmpty, !password.trimmed.isEmpty, !username.contains(":"),
              !username.contains(where: { $0.isNewline }), !password.contains(where: { $0.isNewline }),
              !address.trimmed.contains(where: { $0.isWhitespace }),
              url.port.map({ (1...65535).contains($0) }) ?? true else {
            throw Failure("请输入 HTTPS WebDAV 目录、用户名和应用密码")
        }
        root = url
        auth = "Basic " + Data((username + ":" + password).utf8).base64EncodedString()
    }
    private func exchange(_ method:String, _ url:URL, data:Data? = nil, depth:String? = nil) async throws -> (Int,Data) {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil; config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 35
        let session = URLSession(configuration:config,delegate:BlockRedirect(),delegateQueue:nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url:url)
        request.httpMethod = method
        request.setValue(auth,forHTTPHeaderField:"Authorization")
        if method == "PROPFIND" { request.setValue(depth ?? "0",forHTTPHeaderField:"Depth") }
        if let data {
            request.setValue(method == "PROPFIND" ? "application/xml; charset=utf-8" : "application/json",
                             forHTTPHeaderField:"Content-Type")
            request.httpBody = data
        }
        let (stream,response) = try await session.bytes(for:request)
        guard let http = response as? HTTPURLResponse else { throw Failure("WebDAV 响应无效") }
        var bytes = Data()
        let listing = method == "PROPFIND" && depth == "1"
        if (method == "GET" && http.statusCode == 200) || (listing && [200,207].contains(http.statusCode)) {
            let limit = listing ? 2_000_000 : 128000
            for try await byte in stream {
                guard bytes.count < limit else { throw Failure(listing ? "备份目录过大" : "备份文件过大") }
                bytes.append(byte)
            }
        }
        return (http.statusCode,bytes)
    }
    func perform(_ action: String, data: Data? = nil) async throws -> Data {
        var folder = root
        let first = try await exchange("PROPFIND",folder)
        guard (200...299).contains(first.0) else { throw Failure("WebDAV 目录不可用，HTTP \(first.0)") }
        if action == "test" { return Data() }
        for segment in ["BiliPai","backups"] {
            folder = folder.appendingPathComponent(segment,isDirectory:true)
            var (status,_) = try await exchange("PROPFIND",folder)
            if status == 404 && action == "PUT" { status = try await exchange("MKCOL",folder).0 }
            guard (200...299).contains(status) else { throw Failure("备份目录不可用，HTTP \(status)") }
        }
        let result = try await exchange(action,folder.appendingPathComponent(WebDav.legacySettings),data:data)
        guard (200...299).contains(result.0) else { throw Failure("WebDAV 请求失败，HTTP \(result.0)") }
        return result.1
    }
    // WebDavBackupService: list, restore and prune share the same folder as the
    // manual backup. Directory creation stays with perform("PUT").
    private func backups(create:Bool = false) async throws -> URL {
        var folder = root
        let first = try await exchange("PROPFIND",folder)
        guard (200...299).contains(first.0) else { throw Failure("WebDAV 目录不可用，HTTP \(first.0)") }
        for segment in ["BiliPai","backups"] {
            folder = folder.appendingPathComponent(segment,isDirectory:true)
            var (status,_) = try await exchange("PROPFIND",folder)
            if status == 404 && create { status = try await exchange("MKCOL",folder).0 }
            guard (200...299).contains(status) else { throw Failure("备份目录不可用，HTTP \(status)") }
        }
        return folder
    }
    // backupNow: every upload writes a timestamped snapshot, then prunes the rest.
    func upload(_ data:Data, maxRetained:Int = WebDav.defaultMaxRemote) async throws -> String {
        let folder = try await backups(create:true)
        let name = WebDav.settingsName(Date.now.timeIntervalSince1970 * 1000)
        let (status,_) = try await exchange("PUT",folder.appendingPathComponent(name),data:data)
        guard (200...299).contains(status) else { throw Failure("上传失败，HTTP \(status)") }
        _ = try? await prune(maxRetained)
        return name
    }
    // restoreLatest: the newest snapshot wins.
    func latestSettings() async throws -> Data {
        if let entry = WebDav.selectLatest(try await list()) { return try await fetch(entry) }
        return try await perform("GET")
    }
    func list() async throws -> [WebDavBackupEntry] {
        let folder = try await backups()
        let (status,data) = try await exchange("PROPFIND",folder,data:Data(WebDav.propfindBody.utf8),depth:"1")
        guard status == 200 || status == 207 else { throw Failure("读取目录失败，HTTP \(status)") }
        return WebDav.parse(String(decoding:data,as:UTF8.self), settingsOnly:true)
    }
    func fetch(_ entry:WebDavBackupEntry) async throws -> Data {
        guard WebDav.isSettingsSnapshot(entry.fileName) else { throw Failure("无效的 iOS 配置快照") }
        let folder = try await backups()
        let (status,data) = try await exchange("GET",folder.appendingPathComponent(entry.fileName))
        guard status == 200 else { throw Failure("下载备份失败，HTTP \(status)") }
        return data
    }
    func delete(_ entry:WebDavBackupEntry) async throws {
        guard WebDav.isSettingsSnapshot(entry.fileName) else { throw Failure("只能删除 iOS 配置快照") }
        let folder = try await backups()
        let (status,_) = try await exchange("DELETE",folder.appendingPathComponent(entry.fileName))
        guard [200,202,204,404].contains(status) else { throw Failure("删除备份失败，HTTP \(status)") }
    }
    // A failed prune never blocks the upload that just succeeded.
    func prune(_ max:Int) async throws -> [WebDavBackupEntry] {
        guard max > 0 else { return [] }
        let stale = WebDav.settingsToPrune(try await list(),maxRetained:max)
        for entry in stale { try? await delete(entry) }
        return stale
    }

    private final class BlockRedirect: NSObject,URLSessionTaskDelegate {
        func urlSession(_ session:URLSession, task:URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request:URLRequest, completionHandler:@escaping (URLRequest?)->Void) {
            completionHandler(nil)
        }
    }
}
