// GPL-3.0 · BiliPai Anime4KConfig, VideoEnhancementPluginApi and output policies.
import Foundation

struct PlayerEnhancement:Codable,Equatable,Sendable {
    // The host switch is independent of the plugin's persisted configuration.
    static let key = "videoEnhancementConfig"
    static let pluginKey = "videoEnhancementEnabled"
    static let defaultSharpness:Float = 0.9
    static let firstFrameTimeoutMS = 3_000
    static let maxSourceToOutputScale:Float = 1.2

    enum Preset:String,Codable,CaseIterable,Identifiable,Sendable {
        case fast = "FAST"
        case quality = "QUALITY"
        var id:String { rawValue }
        var title:String { self == .fast ? "效率档" : "质量档" }
        // Anime4KShaderRepository's dispatch order. The iOS renderer must
        // separately establish that it supports the selected chain.
        var shaderFiles:[String] {
            switch self {
            case .fast:
                return ["Anime4K_Clamp_Highlights.glsl","Anime4K_Restore_CNN_M.glsl",
                        "Anime4K_Restore_CNN_S.glsl","Anime4K_Upscale_CNN_x2_M.glsl",
                        "Anime4K_AutoDownscalePre_x2.glsl","Anime4K_AutoDownscalePre_x4.glsl",
                        "Anime4K_Upscale_CNN_x2_S.glsl"]
            case .quality:
                return ["Anime4K_Clamp_Highlights.glsl","Anime4K_Restore_CNN_VL.glsl",
                        "Anime4K_Upscale_CNN_x2_VL.glsl","Anime4K_AutoDownscalePre_x2.glsl",
                        "Anime4K_AutoDownscalePre_x4.glsl","Anime4K_Upscale_CNN_x2_M.glsl"]
            }
        }
    }
    enum Algorithm:String,Codable,CaseIterable,Identifiable,Sendable {
        case anime4k = "ANIME4K"
        case fsr = "FSR_1_0"
        var id:String { rawValue }
        var title:String { self == .anime4k ? "Anime4K" : "FSR 1.0" }
    }
    var preset:Preset
    var algorithm:Algorithm
    var sharpness:Float {
        didSet { sharpness = Self.normalize(sharpness) }
    }
    var rememberAcrossVideos:Bool {
        didSet { if !rememberAcrossVideos { rememberedEnabled = false } }
    }
    var rememberedEnabled:Bool

    init(preset:Preset = .fast,algorithm:Algorithm = .anime4k,sharpness:Float = 0.9,
         rememberAcrossVideos:Bool = false,rememberedEnabled:Bool = false) {
        self.preset = preset
        self.algorithm = algorithm
        self.sharpness = Self.normalize(sharpness)
        self.rememberAcrossVideos = rememberAcrossVideos
        self.rememberedEnabled = rememberAcrossVideos && rememberedEnabled
    }
    private enum CodingKeys:String,CodingKey {
        case preset,algorithm,rememberAcrossVideos,rememberedEnabled
        case sharpness = "fsrSharpness"
    }
    init(from decoder:Decoder) throws {
        let values = try decoder.container(keyedBy:CodingKeys.self)
        if try values.decodeIfPresent(String.self,forKey:.preset) == "BALANCED" {
            // The retired middle preset used the Kazumi efficiency chain.
            self.init()
            return
        }
        self.init(preset:try values.decodeIfPresent(Preset.self,forKey:.preset) ?? .fast,
                  algorithm:try values.decodeIfPresent(Algorithm.self,forKey:.algorithm) ?? .anime4k,
                  sharpness:try values.decodeIfPresent(Float.self,forKey:.sharpness) ?? Self.defaultSharpness,
                  rememberAcrossVideos:try values.decodeIfPresent(Bool.self,forKey:.rememberAcrossVideos) ?? false,
                  rememberedEnabled:try values.decodeIfPresent(Bool.self,forKey:.rememberedEnabled) ?? false)
    }
    static func read(_ raw:String) -> Self? {
        guard !raw.isEmpty,raw.utf8.count <= 4096 else { return nil }
        return try? JSONDecoder().decode(Self.self,from:Data(raw.utf8))
    }
    static func decode(_ raw:String) -> Self { read(raw) ?? Self() }
    var encoded:String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let bytes = try? encoder.encode(self) else { return "{}" }
        return String(decoding:bytes,as:UTF8.self)
    }
    static func normalize(_ value:Float) -> Float {
        guard value.isFinite else { return defaultSharpness }
        return (min(1,max(0,value))*10).rounded()/10
    }
    var rcasStops:Float { 2*(1-sharpness) }

    // VideoEnhancementSessionPolicy. Enabling cross-video memory copies
    // the live switch only after the performance warning is confirmed.
    func initialEnabled(pluginEnabled:Bool) -> Bool {
        pluginEnabled && rememberAcrossVideos && rememberedEnabled
    }
    func confirmsRemember(_ requested:Bool) -> Bool { requested && !rememberAcrossVideos }
    mutating func remember(_ enabled:Bool,current:Bool) {
        rememberAcrossVideos = enabled
        rememberedEnabled = enabled && current
    }
    mutating func toggle(_ enabled:Bool) {
        if rememberAcrossVideos { rememberedEnabled = enabled }
    }
    struct LoadGuard:Equatable,Sendable {
        private(set) var shouldApplyLoadedConfig = true
        mutating func markLocalChange() { shouldApplyLoadedConfig = false }
    }

    enum Thermal:Int,Sendable { case normal,elevated,critical }
    // DeviceThermalBudgetPolicy. iOS serious/critical have raw values 2/3.
    // A missing forecast is ignored. Power saving alone uses the middle tier.
    static func thermal(status:Int,lowPower:Bool,headroom:Float = .nan,
                        elevated:Float = 0.88,critical:Float = 1) -> Thermal {
        let hot = critical.isFinite && critical > 0 ? critical : 1
        let warm = min(hot,elevated.isFinite && elevated > 0 ? elevated : 0.88)
        if status >= 3 || (headroom.isFinite && headroom >= hot) { return .critical }
        if lowPower || status >= 2 || (headroom.isFinite && headroom >= warm) { return .elevated }
        return .normal
    }
    func adjusted(_ tier:Thermal) -> Self {
        guard algorithm == .anime4k else { return self }
        var effective = self
        switch tier {
        case .normal: break
        case .elevated: effective.preset = .fast
        case .critical: effective.algorithm = .fsr
        }
        return effective
    }

    enum Bypass:String,Sendable {
        case none,disabled,unavailable,hdr,pip,audioOnly,inactive
        var title:String {
            switch self {
            case .none: return "画质增强"
            case .disabled: return "画质增强已关闭"
            case .unavailable: return "当前设备无法使用所选增强方式"
            case .hdr: return "HDR 或杜比视界使用原画面"
            case .pip: return "画中画使用原画面"
            case .audioOnly: return "仅播放音频"
            case .inactive: return "回到前台后恢复画质增强"
            }
        }
    }
    static func bypass(enabled:Bool,available:Bool,hdr:Bool,pip:Bool,audioOnly:Bool,started:Bool) -> Bypass {
        if !enabled { return .disabled }
        if !available { return .unavailable }
        if hdr { return .hdr }
        if pip { return .pip }
        if audioOnly { return .audioOnly }
        if !started { return .inactive }
        return .none
    }
    static func fallback(requested:Bool,ready:Bool,displayed:Bool,playing:Bool,items:Int,elapsedMS:Int) -> Bool {
        requested && ready && !displayed && playing && items > 0 && elapsedMS >= firstFrameTimeoutMS
    }

    struct Size:Equatable,Sendable {
        let width,height:Int
        static let minimum = Size(width:1,height:1)
    }
    private static func scaled(_ width:Int,_ height:Int,by scale:Double,limit:Int) -> Size {
        func edge(_ pixels:Int) -> Int {
            let value = (Double(pixels)*scale).rounded()
            // Avoid converting Double(Int.max), which rounds up to 2^63.
            if value >= Double(limit) { return limit }
            return max(1,Int(exactly:value) ?? 1)
        }
        return Size(width:edge(width),height:edge(height))
    }
    // Anime4K preserves native resolution until the GPU texture limit.
    static func input(width:Int,height:Int,maxTexture:Int) -> Size {
        guard width > 0,height > 0,maxTexture > 0 else { return .minimum }
        let edge = max(width,height)
        if edge <= maxTexture { return Size(width:width,height:height) }
        return scaled(width,height,by:Double(maxTexture)/Double(edge),limit:maxTexture)
    }
    static func allowsFSR(width:Int,height:Int,outputWidth:Int,outputHeight:Int) -> Bool {
        guard width > 0,height > 0,outputWidth > 0,outputHeight > 0 else { return false }
        return Float(width) <= Float(outputWidth)*maxSourceToOutputScale &&
            Float(height) <= Float(outputHeight)*maxSourceToOutputScale
    }
    // FSR 1.0 reconstructs at least 1:1 when possible. Limit each axis
    // to 2x, keeping one scale for both axes even at a texture boundary.
    static func target(width:Int,height:Int,outputWidth:Int,outputHeight:Int,maxTexture:Int) -> Size {
        guard width > 0,height > 0,outputWidth > 0,outputHeight > 0,maxTexture > 0 else { return .minimum }
        let requested = min(Double(outputWidth)/Double(width),Double(outputHeight)/Double(height))
        let texture = Double(maxTexture)/Double(max(width,height))
        let scale = min(max(1,requested),min(2,texture))
        return scaled(width,height,by:scale,limit:maxTexture)
    }
    enum ScaleMode:Sendable { case fit,crop,stretch }
    struct Transform:Equatable,Sendable {
        let scaleX,scaleY:Float
        static let identity = Transform(scaleX:1,scaleY:1)
    }
    static func transform(width:Int,height:Int,outputWidth:Int,outputHeight:Int,mode:ScaleMode) -> Transform {
        guard width > 0,height > 0,outputWidth > 0,outputHeight > 0 else { return .identity }
        let source = Float(width)/Float(height)
        let output = Float(outputWidth)/Float(outputHeight)
        guard source.isFinite,output.isFinite,source > 0,output > 0 else { return .identity }
        switch mode {
        case .fit: return Transform(scaleX:min(1,source/output),scaleY:min(1,output/source))
        case .crop: return Transform(scaleX:max(1,source/output),scaleY:max(1,output/source))
        case .stretch: return .identity
        }
    }
}
