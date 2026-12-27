// GPL-3.0 · BiliPai HomeCoverPreloadWindowPolicy, HomeFeedCoverPreload and VideoCardCoverRatio.
import SwiftUI
import ImageIO

// Visible cards and their neighbours share a bounded, memory-only cache.
actor CardImages {
    static let shared = CardImages()
    private let cache = NSCache<NSString,UIImage>()
    private let http:URLSession
    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 9
        config.timeoutIntervalForResource = 16
        config.httpMaximumConnectionsPerHost = 5
        http = URLSession(configuration:config)
        cache.totalCostLimit = CoverWindow.maxBytes
        cache.countLimit = CoverWindow.maxItems
    }
    private final class DirectImage:NSObject,URLSessionTaskDelegate {
        func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                        newRequest request:URLRequest,completionHandler:@escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
    func image(_ url:URL,pixels:Int,near:Bool? = nil,creator:Bool = false,cachedOnly:Bool = false,
               spriteNeighbour:Bool = false) async -> UIImage? {
        guard pixels > 0,!Task.isCancelled else { return nil }
        if creator,CreatorAppearance.image(url.absoluteString) != url { return nil }
        let prefix = creator ? "creator-" : ""
        let key = "\(prefix)\(pixels)-\(url.absoluteString)" as NSString
        if let image = cache.object(forKey:key) { return image }
        if cachedOnly { return nil }
        var request = URLRequest(url:url)
        if let near {
            guard let host = url.host?.lowercased(),["hdslb.com","biliimg.com","bilibili.com"].contains(where:{
                host == $0 || host.hasSuffix("."+$0)
            }) else { return nil }
            request.allowsConstrainedNetworkAccess = false
            request.allowsExpensiveNetworkAccess = near
        }
        if spriteNeighbour {
            guard PlayerShots.spriteURL(url.absoluteString) == url,!Task.isCancelled else { return nil }
            request.allowsCellularAccess = false
            request.allowsConstrainedNetworkAccess = false
            request.allowsExpensiveNetworkAccess = false
            request.networkServiceType = .background
        }
        let delegate = creator || spriteNeighbour ? DirectImage() : nil
        guard let (data,response) = try? await http.data(for:request,delegate:delegate),!Task.isCancelled,
              (!creator && !spriteNeighbour) || response.url == url,
              (response as? HTTPURLResponse)?.statusCode == 200,data.count <= 12*1024*1024,
              let source = CGImageSourceCreateWithData(data as CFData,nil) else { return nil }
        let options:[CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceShouldCacheImmediately:true,kCGImageSourceCreateThumbnailWithTransform:true,
            kCGImageSourceThumbnailMaxPixelSize:pixels]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary),!Task.isCancelled else { return nil }
        let image = UIImage(cgImage:thumbnail)
        let cost = thumbnail.bytesPerRow*thumbnail.height
        if cost <= CoverWindow.maxBytes { cache.setObject(image,forKey:key,cost:cost) }
        return image
    }
}

struct CardPoster:View {
    let sources:[URL]
    let fit:Bool
    @Environment(\.displayScale) private var scale
    @State private var loaded:(url:URL,picture:UIImage)?
    var body:some View {
        GeometryReader { box in
            let pixels = CardRatio.pixels(width:box.size.width,scale:scale)
            ZStack {
                Color.black.opacity(fit ? 0.94 : 0.08)
                if let loaded,sources.contains(loaded.url) {
                    Image(uiImage:loaded.picture).resizable()
                        .aspectRatio(contentMode:fit ? .fit : .fill)
                        .frame(width:box.size.width,height:box.size.height).clipped()
                } else { Image(systemName:"play.rectangle.fill").foregroundStyle(.secondary) }
            }
            .task(id:PictureKey(sources:sources,pixels:pixels)) {
                for url in sources {
                    if let image = await CardImages.shared.image(url,pixels:pixels),!Task.isCancelled {
                        loaded = (url,image)
                        return
                    }
                    if Task.isCancelled { return }
                }
            }
        }.accessibilityHidden(true).clipped()
    }
    private struct PictureKey:Hashable { let sources:[URL]; let pixels:Int }
}

struct FeedPosterPreload:ViewModifier {
    @Environment(Library.self) private var library
    @State private var feedID = UUID()
    let items:[Media]
    let columns:Int
    let width:Int
    @AppStorage("coverRatio") private var ratioID = CardRatio.standard.rawValue
    @AppStorage("coverPreload") private var enabled = true
    @AppStorage("privateMode") private var privateMode = false
    @Environment(\.displayScale) private var scale
    @Environment(\.scenePhase) private var phase
    @State private var visible = Set<String>()
    @State private var backwards = false
    @State private var moving = false
    private struct Plan:Hashable {
        let pixels:Int
        let columns:Int
        let urls:[URL]
    }
    private var plan:Plan? {
        guard phase == .active,enabled,!privateMode,columns > 0,
              let range = CoverWindow.range(visible:visible,ids:items.map(\.id)) else { return nil }
        let ratio = CardRatio(rawValue:ratioID) ?? .standard
        let cell = Double(width-20-7*(columns-1))/Double(columns)
        let pixels = CardRatio.pixels(width:cell,scale:scale)
        let limit = CoverWindow.budget(width:pixels,height:Int(ceil(Double(pixels)/ratio.ratio)))
        let device = ProcessInfo.processInfo
        let nearOnly = moving || device.isLowPowerModeEnabled || device.physicalMemory <= 4*1024*1024*1024
        let targets = CoverWindow.candidates(range,total:items.count,columns:columns,budget:limit,
                                             backwards:backwards,nearOnly:nearOnly,constrained:false)
        var seen = Set<URL>()
        let urls = targets.compactMap { index -> URL? in
            guard items[index].kind == .video,let url = ratio.sources(items[index]).first,seen.insert(url).inserted else { return nil }
            return url
        }
        return urls.isEmpty ? nil : Plan(pixels:pixels,columns:columns,urls:urls)
    }
    func body(content:Content) -> some View {
        let request = plan
        content.onScrollTargetVisibilityChange(idType:String.self,threshold:0.1) { ids in
            let keys = items.map(\.id)
            let next = Set(ids)
            if let last = CoverWindow.range(visible:visible,ids:keys),let current = CoverWindow.range(visible:next,ids:keys),
               last.lowerBound != current.lowerBound { backwards = current.lowerBound < last.lowerBound }
            visible = next
            library.playbackRelease.activity()
        }
        .onAppear { library.playbackRelease.activity() }
        .onScrollPhaseChange { _,phase in
            moving = phase.isScrolling
            library.playbackRelease.scrolling(feedID,active:moving)
        }
        .onDisappear {
            moving = false
            library.playbackRelease.scrolling(feedID,active:false)
        }
        .task(id:request,priority:.utility) {
            guard let request else { return }
            do { try await Task.sleep(for:.milliseconds(140)) } catch { return }
            for start in stride(from:0,to:request.urls.count,by:2) {
                if Task.isCancelled { return }
                await withTaskGroup(of:Void.self) { group in
                    for index in start..<min(start+2,request.urls.count) {
                        group.addTask {
                            _ = await CardImages.shared.image(request.urls[index],pixels:request.pixels,near:index < request.columns)
                        }
                    }
                }
            }
        }
    }
}
