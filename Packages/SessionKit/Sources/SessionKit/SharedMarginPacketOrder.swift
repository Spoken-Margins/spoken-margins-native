import Foundation

/// The one order a friend's Margins from one packet play and list in when they tie on place (#7242): the packet's own
/// record order (`packageScopedId`: "margin-0001", "margin-0002", ...), which every phone reads from the same file.
/// Nothing else that survives the packet can say which came first: the records' times are the export's, cut to whole
/// seconds, and each phone gives the Margins random ids of its own.
///
/// Record order is the sender's draft order, not always the order they were recorded in. Margins from different packets
/// are never reordered by this.
public enum SharedMarginPacketOrder {
    /// Whether `lhs` comes before `rhs` in their packet. Only means something for two Margins of one layer, which is one
    /// packet's. Numbers compare as numbers, so a writer that doesn't pad them still reads "margin-2" before "margin-10".
    public static func precedes(_ lhs: ImportedCommentaryInterjection, _ rhs: ImportedCommentaryInterjection) -> Bool {
        switch lhs.packageScopedId.compare(rhs.packageScopedId, options: .numeric) {
        case .orderedAscending: true
        case .orderedDescending: false
        case .orderedSame: lhs.packageScopedId == rhs.packageScopedId ? lhs.id < rhs.id : lhs.packageScopedId < rhs.packageScopedId
        }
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
