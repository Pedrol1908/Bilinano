// GPL-3.0 · BpxSandboxRuntime, BpxSettingsPolicy, BpxNetworkGuard (711).
import Foundation
import CryptoKit

struct BpxMediaPermissionError:Error {}

enum BpxMediaSessionPolicy {
    typealias Grants = [String:Set<String>]

    struct Plan {
        let settings:[String:Any]
        let http:BpxHTTPPolicy.Access?
        let persistent:Bool
        let lifetime:TimeInterval
        let timeout:TimeInterval
        var domains:Set<String> { http?.domains ?? [] }
    }

    // The activation ID is replaced when settings or grants change. The nonce
    // in HistoryScope also separates two logins with the same account.
    struct Key:Hashable {
        let scope:HistoryScope
        let installation:UUID
        let provider:String
        let revision:String
        let mount:BpxMediaSource.Mount
        let fingerprint:Data

        init(scope:HistoryScope,installation:UUID,provider:String,revision:String,
             mount:BpxMediaSource.Mount,fields:Data) {
            self.scope = scope
            self.installation = installation
            self.provider = provider
            self.revision = revision
            self.mount = mount
            fingerprint = Data(SHA256.hash(data:fields))
        }
    }

    static func validate(_ grants:Grants,source:BpxMediaSource,values:[String:String],enabled:Bool) throws {
        guard !grants.isEmpty else { return }
        let slots = Set(source.mounts.map(\.slot))
        let allowed = try source.allowedDomains(values)
        guard enabled,source.usesHTTP,Set(grants.keys).isSubset(of:slots),
              grants.values.allSatisfy({ !$0.isEmpty && $0.isSubset(of:allowed) }) else {
            throw BpxMediaPermissionError()
        }
    }

    static func plan(source:BpxMediaSource,mount:BpxMediaSource.Mount,
                     values:[String:String],grants:Grants) throws -> Plan {
        guard source.mounts.contains(mount) else { throw BpxMediaPermissionError() }
        let normalized = source.usesHTTP ? try source.validatedValues(values) : source.form.resolved(values)
        try validate(grants,source:source,values:normalized,enabled:true)
        let allowed:Set<String> = source.usesHTTP ? try source.allowedDomains(normalized) : []
        let approved = grants[mount.slot] ?? []
        let access:BpxHTTPPolicy.Access?
        if source.usesHTTP && !allowed.isEmpty {
            guard !approved.isEmpty else { throw BpxMediaPermissionError() }
            access = try BpxHTTPPolicy.Access(declared:allowed,authorized:approved)
        } else {
            // Empty subscriptions are the upstream template's built-in demo.
            // Never silently substitute it for an unapproved subscription.
            guard !source.usesHTTP || source.officialIPTV else { throw BpxMediaPermissionError() }
            access = nil
        }
        var settings = source.form.typed(normalized)
        for key in source.urlKeys where settings[key] != nil {
            guard let raw = settings[key] as? String,let access,(try? access.target(raw)) != nil else {
                settings[key] = ""
                continue
            }
        }
        let cacheOff = source.officialIPTV && normalized["cacheMinutes"] == "0"
        let lifetime:TimeInterval
        switch mount.slot {
        case "channel.feed","media.detail":lifetime = 60
        case "search.source":lifetime = 30
        case "media.resolve":lifetime = 0
        default:throw BpxMediaPermissionError()
        }
        return Plan(settings:settings,http:access,persistent:source.officialIPTV && !cacheOff && access != nil,
                    lifetime:cacheOff ? 0 : lifetime,timeout:mount.slot == "search.source" ? 10 : 15)
    }
}
