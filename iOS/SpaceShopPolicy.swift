// GPL-3.0 · SpaceShopRepository
import Foundation

struct SpaceShopProduct: Equatable, Sendable {
    let title: String
    let cover: String
    let url: String
    let price: String
    let labels: String
    let benefits: String
    let source: String
}

struct SpaceShopPage: Equatable, Sendable {
    let products: [SpaceShopProduct]
    let moreURL: String?
    let moreLabel: String
}

enum SpaceShop {
    // The first batch comes from the API; later browsing is handed to the shop web page.
    static func page(_ data: Wire) -> SpaceShopPage {
        var products = [SpaceShopProduct]()
        for item in data["data"].list {
            let price = item["netPrice"]
            let amount = [price["pricePrefix"].text, price["priceSymbol"].text + price["netPrice"].text]
                .filter { !$0.isEmpty }.joined(separator: " ")
            let labels = item["belowLabels"].list.map { $0["title"].text }
                .filter { !$0.isEmpty }.joined(separator: " | ")
            let benefits = item["benefitInfos"].list
                .map { $0["prefix"].text + $0["amount"].text + $0["suffix"].text }
                .filter { !$0.isEmpty }.joined(separator: " | ")
            products.append(SpaceShopProduct(title: item["title"].text,
                                             cover: item["cover"]["url"].text,
                                             url: item["cardUrl"].text,
                                             price: amount,
                                             labels: labels,
                                             benefits: benefits,
                                             source: item["itemSourceName"].text))
        }
        let more = data["showMoreTab"].int != 0 || data["showMoreTab"].text == "true"
        let label = data["showMoreDesc"].text
        return SpaceShopPage(products: products,
                             moreURL: more ? webURL(data["clickUrl"].text) : nil,
                             moreLabel: label.isEmpty ? "查看更多" : label)
    }

    // shopWebUrl: an http(s) link is used as is; a hierarchical link is only
    // accepted through its url query parameter, and the target must be http(s).
    struct SpaceUpowerItem: Identifiable, Equatable, Sendable {
        let mid:Int
        let nickname:String
        let avatar:String
        let day:Int
        var id:Int { mid }
    }

    struct SpaceUpowerLevel: Identifiable, Equatable, Sendable {
        let privilegeType:Int
        let name:String
        let memberTotal:Int
        var id:Int { privilegeType }
    }

    struct SpaceUpowerPage: Equatable, Sendable {
        let items:[SpaceUpowerItem]
        let levels:[SpaceUpowerLevel]
        let selected:Int?
        let total:Int
    }

    // Upower rank: rank_info plus the level tabs used by the space header.
    static func upower(_ data:Wire, requested:Int? = nil) -> SpaceUpowerPage {
        let root = data["data"].exists ? data["data"] : data
        var items:[SpaceUpowerItem] = []
        for row in root["rank_info"].list {
            guard row["mid"].int > 0 else { continue }
            items.append(SpaceUpowerItem(mid:row["mid"].int,nickname:row["nickname"].text,
                                         avatar:row["avatar"].text,day:row["day"].int))
        }
        var levels:[SpaceUpowerLevel] = []
        for row in root["level_info"].list {
            let type = row["privilege_type"].int
            guard type >= 0,!levels.contains(where:{ $0.privilegeType == type }) else { continue }
            levels.append(SpaceUpowerLevel(privilegeType:type,name:row["name"].text,
                                           memberTotal:row["member_total"].int))
        }
        let selected = root["privilege_type"].int > 0 ? root["privilege_type"].int : requested
        let total = levels.reduce(0) { $0 + $1.memberTotal }
        return SpaceUpowerPage(items:items,levels:levels,selected:selected,total:total)
    }

    struct SpaceGuardItem: Identifiable, Equatable, Sendable {
        let uid:Int
        let username:String
        let face:String
        let guardLevel:Int
        var id:Int { uid }
    }

    struct SpaceGuardPage: Equatable, Sendable {
        let items:[SpaceGuardItem]
        let hasMore:Bool
    }

    // Member guard: guard_top_list uses uid/username/face/guard_level.
    static func guardPage(_ data:Wire) -> SpaceGuardPage {
        let root = data["data"].exists ? data["data"] : data
        var items:[SpaceGuardItem] = []
        for row in root["guard_top_list"].list {
            guard row["uid"].int > 0 else { continue }
            items.append(SpaceGuardItem(uid:row["uid"].int,username:row["username"].text,
                                        face:row["face"].text,guardLevel:row["guard_level"].int))
        }
        return SpaceGuardPage(items:items,hasMore:root["has_more"].int == 1)
    }

    struct SpaceMedalItem: Identifiable, Equatable, Sendable {
        let id:Int
        let targetName:String
        let targetIcon:String
        let link:String
        let liveStatus:Int
        let medalName:String
        let medalLevel:Int
        let wearing:Bool
    }

    struct SpaceMedalPage: Equatable, Sendable {
        let items:[SpaceMedalItem]
        let count:Int
        let name:String
    }

    // Medal wall: target_name/target_icon plus uinfo_medal and medal_info.wearing_status.
    static func medalPage(_ data:Wire) -> SpaceMedalPage {
        let root = data["data"].exists ? data["data"] : data
        var items:[SpaceMedalItem] = []
        for row in root["list"].list {
            let medal = row["uinfo_medal"]
            let id = medal["id"].int > 0 ? medal["id"].int : medal["ruid"].int
            guard id > 0 else { continue }
            items.append(SpaceMedalItem(id:id,targetName:row["target_name"].text,
                                        targetIcon:row["target_icon"].text,link:row["link"].text,
                                        liveStatus:row["live_status"].int,
                                        medalName:medal["name"].text,medalLevel:medal["level"].int,
                                        wearing:row["medal_info"]["wearing_status"].int == 1))
        }
        return SpaceMedalPage(items:items,count:root["count"].int,name:root["name"].text)
    }

    static func webURL(_ raw: String) -> String? {
        let trimmed = raw.trimmed
        guard !trimmed.isEmpty,let url = URL(string: trimmed) else { return nil }
        if let scheme = url.scheme?.lowercased(),scheme == "http" || scheme == "https" { return trimmed }
        guard let components = URLComponents(string: trimmed),
              let value = components.queryItems?.first(where: { $0.name == "url" })?.value,
              let target = URL(string: value),let scheme = target.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        return value
    }
}
