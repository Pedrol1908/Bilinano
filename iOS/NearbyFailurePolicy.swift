// GPL-3.0 · NearbyConnectionFailure.kt and NearbyConnectionFailureTest.kt.
import Foundation

// A closed list of user-facing failures. Never retain an NSError, a URL,
// a peer-supplied string or an underlying certificate in a connection error.
struct NearbyFailurePolicy:Error,CustomNSError,Equatable,Sendable {
    enum Stage:Int,CaseIterable,Sendable { case prepare,connect,handshake,confirm }
    enum Reason:Int,Sendable {
        case unavailable,cancelled,permission,offline,unreachable,refused,timeout,peerClosed
        case encryption,identity,incompatible,malformed,invalidCode,expired,declined,busy,duplicate
    }
    let stage:Stage
    let reason:Reason

    // Keep the numeric category through NSError wrapping, including an
    // NSUnderlyingErrorKey whose value was bridged before being stored.
    static var errorDomain:String { "BiliPai.Nearby.Connection" }
    var errorCode:Int { stage.rawValue * 100 + reason.rawValue }
    var errorUserInfo:[String:Any] { [:] }

    var hint:String {
        switch reason {
        case .cancelled:return ""
        case .permission:return "没有本地网络权限，请在系统设置中允许 BiliPai 访问本地网络"
        case .offline:return "局域网连接已断开，请将两台设备连到同一 Wi-Fi 或有线网络"
        case .unreachable:return "对端设备不可达，请确认两台设备能在同一局域网内互相访问"
        case .refused:return "连接被拒绝，请确认对端已开启设备接力并保持前台运行"
        case .timeout:
            switch stage {
            case .connect:return "连接地址超时，请检查两台设备的网络是否互通"
            case .handshake:return "加密握手超时，请确认对端仍在前台并开启了设备接力"
            case .prepare:return "准备设备接力超时，请检查本地网络后重试"
            case .confirm:return "等待对端确认超时，请让对端保持前台并确认配对或播放请求"
            }
        case .peerClosed:return "对端关闭了连接，请让对端保持设备接力开启后重新连接"
        case .encryption:return "加密握手失败，请在对端重新生成配对码，或解除旧配对后重试"
        case .identity:return "设备身份与配对记录不匹配，请核对设备并重新配对"
        case .incompatible:return "两端设备接力协议不兼容，请使用支持相同协议的版本"
        case .malformed:return "对端的接力消息格式无效，已停止本次连接"
        case .invalidCode:return "配对码格式不正确，请使用另一台设备复制的完整配对码"
        case .expired:return "对端配对码已失效，请重新生成完整配对码"
        case .declined:return "对端未同意本次请求"
        case .busy:return "接力请求过多，请等当前操作结束后重试"
        case .duplicate:return "此设备已有接力连接，请使用现有连接"
        case .unavailable:
            switch stage {
            case .prepare:return "无法准备设备身份或地址，请确认两端已开启设备接力并连接局域网"
            case .connect:return "无法连接对端，请检查网络及对端的设备接力开关"
            case .handshake:return "无法建立加密连接，请核对配对信息"
            case .confirm:return "对端未完成配对或播放确认，请查看对端提示"
            }
        }
    }

    // This permits a new idle connection only. A failed pairing, transfer
    // or playback operation must never be replayed after a reconnect.
    var retryable:Bool {
        switch reason {
        case .offline,.unreachable,.refused,.peerClosed,.timeout:return true
        case .unavailable:return stage == .connect
        default:return false
        }
    }

    static func hint(_ error:Error,stage:Stage) -> String { classify(error,stage:stage).hint }
    static func cancelled(_ error:Error) -> Bool { classify(error,stage:.confirm).reason == .cancelled }
    static func canReconnect(_ error:Error) -> Bool { classify(error,stage:.connect).retryable }

    static func posix(_ code:POSIXErrorCode,stage:Stage) -> Self {
        let reason:Reason
        switch code {
        case .ECANCELED:reason = .cancelled
        case .EPERM,.EACCES:reason = .permission
        case .ENETDOWN,.ENETRESET,.ENOTCONN:reason = .offline
        case .EHOSTDOWN,.EHOSTUNREACH,.ENETUNREACH,.EADDRNOTAVAIL:reason = .unreachable
        case .ECONNREFUSED:reason = .refused
        case .ECONNRESET,.ECONNABORTED,.EPIPE:reason = .peerClosed
        case .ETIMEDOUT:reason = .timeout
        default:reason = .unavailable
        }
        return Self(stage:stage,reason:reason)
    }

    private static func urlReason(_ code:Int) -> Reason {
        switch code {
        case URLError.cancelled.rawValue:return .cancelled
        case URLError.notConnectedToInternet.rawValue,URLError.networkConnectionLost.rawValue:return .offline
        case URLError.cannotFindHost.rawValue,URLError.dnsLookupFailed.rawValue:return .unreachable
        case URLError.cannotConnectToHost.rawValue:return .refused
        case URLError.timedOut.rawValue:return .timeout
        case URLError.secureConnectionFailed.rawValue,URLError.serverCertificateUntrusted.rawValue,
             URLError.serverCertificateHasBadDate.rawValue,URLError.serverCertificateHasUnknownRoot.rawValue,
             URLError.serverCertificateNotYetValid.rawValue,URLError.clientCertificateRejected.rawValue,
             URLError.clientCertificateRequired.rawValue:return .encryption
        default:return .unavailable
        }
    }

    static func classify(_ error:Error,stage:Stage) -> Self {
        var cursor:Error? = error
        var fallback = Self(stage:stage,reason:.unavailable)
        for _ in 0..<8 {
            guard let current = cursor else { break }
            if let known = current as? Self { return known }
            if current is CancellationError { return Self(stage:stage,reason:.cancelled) }
            let detail = current as NSError
            if detail.domain == errorDomain,detail.code >= 0,
               let original = Stage(rawValue:detail.code/100),let reason = Reason(rawValue:detail.code%100) {
                return Self(stage:original,reason:reason)
            }
            let reason:Reason
            if detail.domain == NSPOSIXErrorDomain,let raw = Int32(exactly:detail.code),
               let code = POSIXErrorCode(rawValue:raw) {
                reason = posix(code,stage:stage).reason
            } else if detail.domain == NSURLErrorDomain {
                reason = urlReason(detail.code)
            } else if current is DecodingError {
                reason = stage == .prepare ? .invalidCode : .malformed
            } else { reason = .unavailable }
            if reason == .cancelled { return Self(stage:stage,reason:.cancelled) }
            if reason == .permission || (reason == .encryption && fallback.reason != .permission) ||
                (fallback.reason == .unavailable && reason != .unavailable) {
                fallback = Self(stage:reason == .encryption ? .handshake : stage,reason:reason)
            }
            cursor = detail.userInfo[NSUnderlyingErrorKey] as? Error
        }
        return fallback
    }

    // Called only after the normal strict decoder rejected the frame. This
    // inspection selects an explanation; it cannot turn invalid data into a message.
    static func rejectedFrame(_ body:Data,expectedID:String,version:Int) -> Self {
        struct Header:Decodable { let version:Int?; let id:String? }
        if body.count <= 32_768,let info = try? JSONDecoder().decode(Header.self,from:body) {
            if let peerVersion = info.version,peerVersion != version {
                return Self(stage:.confirm,reason:.incompatible)
            }
            if let peerID = info.id,peerID != expectedID { return Self(stage:.confirm,reason:.identity) }
        }
        return Self(stage:.confirm,reason:.malformed)
    }
}
