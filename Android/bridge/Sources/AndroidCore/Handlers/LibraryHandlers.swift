import Foundation
import SessionKit

/// Library items, collections, search and the trash.
enum LibraryHandlers {
    struct Row: Encodable {
        let id: String, title: String, mediaType: String, status: String
        let author: String?, sourceTitle: String?, sourceURL: String?, createdAt: Date?, publishedAt: String?
        let mediaURL: String?, durationMs: Int?, textCharacterCount: Int?, finished: Bool
    }
    struct AddText: Decodable { let title: String; let text: String }
    struct ID: Codable { let id: String }

    static let table: [String: CoreHandler] = [
        "library.list": method { (_: Nothing) in
            try CoreContext.current().store.listItemSummaries().map { item in
                Row(id: item.id, title: item.title, mediaType: item.mediaType, status: item.status, author: item.author,
                    sourceTitle: item.sourceTitle, sourceURL: item.sourceURL, createdAt: item.createdAt,
                    publishedAt: item.publishedAt, mediaURL: item.media?.url, durationMs: item.media?.durationMs,
                    textCharacterCount: item.textCharacterCount, finished: item.sourceCompletedAt != nil)
            }
        },
        "library.item": method { (input: ID) in try CoreContext.current().store.loadItem(id: input.id) },
        "library.addText": method { (input: AddText) in
            let id = "item-\(UUID().uuidString.lowercased())"
            var item = Item(id: id, title: input.title, mediaType: "text", text: input.text, externalReference: nil, status: "ready")
            item.createdAt = Date()
            try CoreContext.current().store.saveItem(item)
            return ID(id: id)
        },
    ]
}
