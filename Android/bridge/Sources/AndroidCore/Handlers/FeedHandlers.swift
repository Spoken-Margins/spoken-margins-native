import Foundation
import SessionKit
import SessionKitFeeds

/// Following: feeds, episodes, search, OPML and link resolution.
enum FeedHandlers {
    struct Parse: Decodable { let path: String; let contentType: String? }
    struct Feed: Encodable {
        struct Entry: Encodable {
            let id: String, title: String, url: String, audioURL: String?, durationMs: Int?, publishedAt: Date?, imageURL: String?
        }
        let title: String, imageURL: String?, entries: [Entry]
    }

    static let table: [String: CoreHandler] = [
        "feeds.parseFile": method { (input: Parse) in
            let feed = try FeedParser().parse(data: Data(contentsOf: URL(fileURLWithPath: input.path)), contentType: input.contentType)
            return Feed(title: feed.title, imageURL: feed.imageURL, entries: feed.items.map {
                .init(id: $0.id, title: $0.title, url: $0.url, audioURL: $0.audioURL, durationMs: $0.durationMs,
                      publishedAt: $0.publishedAt, imageURL: $0.imageURL)
            })
        },
    ]
}
