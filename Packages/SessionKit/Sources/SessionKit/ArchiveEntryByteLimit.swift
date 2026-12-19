import Foundation

/// The one rule every reader that unpacks a zip entry follows: count the bytes the entry really inflates to, and stop at
/// the smaller of the size its header declares and the reader's own cap for that kind of entry.
///
/// A zip entry's header states how big the entry will be, but nothing makes the deflate stream agree: a crafted entry can
/// declare a few kilobytes, pass every check made on the header (size caps, compression ratio), and then inflate to
/// gigabytes. ZIPFoundation's `extract(_:consumer:)` hands over every inflated chunk without comparing the running length
/// with the header. So a reader that checks only the header, then appends every chunk, can be made to fill memory. Each
/// reader passes every chunk through `admit(_:)` before it keeps it, and throws its own "too large" error on `false`.
///
/// An honest entry inflates to exactly its declared size, so no real file ever reaches the limit.
public struct ArchiveEntryByteLimit: Sendable, Equatable {
    /// The most bytes the entry may produce.
    public let limit: UInt64
    /// The bytes counted so far.
    public private(set) var produced: UInt64 = 0

    public init(declaredSize: UInt64, cap: UInt64) {
        limit = min(declaredSize, cap)
    }

    /// Counts a chunk of `byteCount` inflated bytes. `false` once the entry has produced more than `limit`: stop reading
    /// and drop the entry.
    public mutating func admit(_ byteCount: Int) -> Bool {
        let (next, overflowed) = produced.addingReportingOverflow(UInt64(max(0, byteCount)))
        produced = overflowed ? .max : next
        return !overflowed && next <= limit
    }
}
