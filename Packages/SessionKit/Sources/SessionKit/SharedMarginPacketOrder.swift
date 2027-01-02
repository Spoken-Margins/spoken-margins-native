import Foundation

/// The one order a friend's Margins from one packet play and list in when they tie on place (#7242): the packet's own
/// record order (`packageScopedId`: "margin-0001", "margin-0002", ...), which every phone reads from the same file.
/// Nothing else that survives the packet can say which came first: the records' times are the export's, cut to whole
/// seconds, and each phone gives the Margins random ids of its own.
///
/// Record order is the sender's draft order, not always the order they were recorded in. Margins from different packets
/// are never reordered by this.
public enum SharedMarginPacketOrder {
    /// A string that sorts one layer's (so one packet's) Margins in its record order, for a list that breaks a tie on
    /// place by id. Every run of digits is padded, so a writer that doesn't pad still reads "margin-2" before
    /// "margin-10". Across layers it sorts by layer id.
    public static func tieKey(_ record: ImportedCommentaryInterjection) -> String {
        var number = "", key = "\(record.layerId)::"
        func flush() {
            guard !number.isEmpty else { return }
            key += String(repeating: "0", count: max(0, 20 - number.count)) + number
            number = ""
        }
        for character in record.packageScopedId {
            if character.isASCII, character.isNumber { number.append(character) } else { flush(); key.append(character) }
        }
        flush()
        return key + "::\(record.id)"
    }

    /// Whether `lhs` comes before `rhs` in their packet. Only means something for two Margins of one layer.
    public static func precedes(_ lhs: ImportedCommentaryInterjection, _ rhs: ImportedCommentaryInterjection) -> Bool {
        tieKey(lhs) < tieKey(rhs)
    }

    /// `sorted` with each run of ties put in packet order, layer by layer. A layer keeps the slots it held in the run and
    /// only its own Margins change places among them, so how two packets interleave stays as it was sorted.
    /// `tied` says whether two neighbours are at the same place from the same sender; `record` is nil for the listener's
    /// own Margins, which stay where they are.
    static func settling<Element>(
        _ sorted: [Element], tied: (Element, Element) -> Bool, record: (Element) -> ImportedCommentaryInterjection?
    ) -> [Element] {
        var result = sorted
        var start = sorted.startIndex
        while start < sorted.endIndex {
            var end = start + 1
            while end < sorted.endIndex, tied(sorted[start], sorted[end]) { end += 1 }
            let slots = (start..<end).filter { record(sorted[$0]) != nil }
            for (_, held) in Dictionary(grouping: slots, by: { record(sorted[$0])?.layerId ?? "" }) {
                let ordered = held.map { sorted[$0] }.sorted {
                    guard let lhs = record($0), let rhs = record($1) else { return false }
                    return precedes(lhs, rhs)
                }
                for (slot, element) in zip(held, ordered) { result[slot] = element }
            }
            start = end
        }
        return result
    }
}
