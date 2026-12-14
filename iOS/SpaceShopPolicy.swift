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
