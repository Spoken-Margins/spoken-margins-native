@_exported import CoreGraphics
public typealias CMTimeValue = Int64; public typealias CMTimeScale = Int32; public typealias CMTimeEpoch = Int64; public typealias CMItemCount = Int
public struct CMTimeFlags: OptionSet, Sendable { public let rawValue: UInt32; public init(rawValue: UInt32) { self.rawValue = rawValue }; public static let valid = Self(rawValue: 1), positiveInfinity = Self(rawValue: 4), indefinite = Self(rawValue: 16) }
/// Real time arithmetic.
public struct CMTime: Sendable, Comparable, Hashable {
    public var value: CMTimeValue, timescale: CMTimeScale, flags: CMTimeFlags, epoch: CMTimeEpoch
    public init(value: CMTimeValue, timescale: CMTimeScale) { self.value = value; self.timescale = timescale; flags = .valid; epoch = 0 }
    public init(seconds: Double, preferredTimescale t: CMTimeScale) { self.init(value: seconds.isFinite ? CMTimeValue((seconds * Double(t)).rounded()) : 0, timescale: t); if !seconds.isFinite { flags = [] } }
    public init() { value = 0; timescale = 0; flags = []; epoch = 0 }
    public static let zero = CMTime(value: 0, timescale: 1), invalid = CMTime()
    public static let indefinite: CMTime = { var t = CMTime(); t.flags = [.valid, .indefinite]; return t }(), positiveInfinity: CMTime = { var t = CMTime(); t.flags = [.valid, .positiveInfinity]; return t }()
    public var isValid: Bool { flags.contains(.valid) }; public var isNumeric: Bool { isValid && !isIndefinite && !isPositiveInfinity }; public var isIndefinite: Bool { flags.contains(.indefinite) }; public var isPositiveInfinity: Bool { flags.contains(.positiveInfinity) }
    public var seconds: Double { isPositiveInfinity ? .infinity : !isNumeric || timescale == 0 ? .nan : Double(value) / Double(timescale) }
    public static func == (a: Self, b: Self) -> Bool { a.flags == b.flags && (a.isNumeric ? a.seconds == b.seconds : true) }
    public func hash(into h: inout Hasher) { h.combine(seconds) }
    public static func < (a: Self, b: Self) -> Bool { a.seconds < b.seconds }
    static func c(_ a: Self, _ b: Self, _ f: (Int64, Int64) -> Int64) -> Self { guard a.isNumeric, b.isNumeric else { return a.isNumeric ? b : a }; if a.timescale == b.timescale { return .init(value: f(a.value, b.value), timescale: a.timescale) }; let t = CMTimeScale(clamping: Int64(a.timescale) * Int64(b.timescale)); return .init(value: f(CMTimeValue(a.seconds * Double(t)), CMTimeValue(b.seconds * Double(t))), timescale: t) }
    public static func + (a: Self, b: Self) -> Self { c(a, b, +) }
    public static func - (a: Self, b: Self) -> Self { c(a, b, -) }
    public func convertScale(_ t: CMTimeScale, method: Int = 0) -> Self { .init(seconds: seconds, preferredTimescale: t) }
}
public func CMTimeGetSeconds(_ t: CMTime) -> Double { t.seconds }
public func CMTimeAdd(_ a: CMTime, _ b: CMTime) -> CMTime { a + b }
public func CMTimeSubtract(_ a: CMTime, _ b: CMTime) -> CMTime { a - b }
public func CMTimeMake(value: Int64, timescale: Int32) -> CMTime { .init(value: value, timescale: timescale) }
public func CMTimeMakeWithSeconds(_ s: Double, preferredTimescale: Int32) -> CMTime { .init(seconds: s, preferredTimescale: preferredTimescale) }
public func CMTimeCompare(_ a: CMTime, _ b: CMTime) -> Int32 { a < b ? -1 : a == b ? 0 : 1 }
public func CMTimeMinimum(_ a: CMTime, _ b: CMTime) -> CMTime { min(a, b) }
public struct CMTimeRange: Equatable, Sendable { public var start: CMTime, duration: CMTime; public init(start: CMTime, duration: CMTime) { self.start = start; self.duration = duration }; public init(start: CMTime, end: CMTime) { self.start = start; duration = end - start }; public var end: CMTime { start + duration }; public func intersection(_ o: CMTimeRange) -> CMTimeRange { let s = max(start, o.start), e = min(end, o.end); return e > s ? .init(start: s, end: e) : .zero }; public func containsTimeRange(_ o: CMTimeRange) -> Bool { o.start >= start && o.end <= end }; public static let invalid = Self(start: .invalid, duration: .invalid), zero = Self(start: .zero, duration: .zero); public var isValid: Bool { start.isValid && duration.isValid }; public var isEmpty: Bool { duration.seconds == 0 }; public func containsTime(_ t: CMTime) -> Bool { t >= start && t < end } }
public func CMTimeRangeGetEnd(_ r: CMTimeRange) -> CMTime { r.end }
public func CMTimeRangeMake(start: CMTime, duration: CMTime) -> CMTimeRange { .init(start: start, duration: duration) }
public final class CMSampleBuffer: @unchecked Sendable {}
public final class CMFormatDescription: @unchecked Sendable { public init() {}; public var audioStreamBasicDescription: AudioStreamBasicDescription? { nil } }
public struct AudioStreamBasicDescription: Sendable { public var mSampleRate = 0.0, mFormatID: UInt32 = 0, mFormatFlags: UInt32 = 0, mBytesPerPacket: UInt32 = 0, mFramesPerPacket: UInt32 = 0, mBytesPerFrame: UInt32 = 0, mChannelsPerFrame: UInt32 = 0, mBitsPerChannel: UInt32 = 0; public init() {} }
public struct AudioBuffer { public var mNumberChannels: UInt32 = 1, mDataByteSize: UInt32 = 0, mData: UnsafeMutableRawPointer?; public init() {} }
public struct AudioBufferList { public var mNumberBuffers: UInt32 = 0, mBuffers = AudioBuffer(); public init() {} }
public struct UnsafeMutableAudioBufferListPointer: RandomAccessCollection, MutableCollection { let p: UnsafeMutablePointer<AudioBufferList>; public init(_ p: UnsafeMutablePointer<AudioBufferList>) { self.p = p }; public var startIndex: Int { 0 }; public var endIndex: Int { Int(p.pointee.mNumberBuffers) }; public subscript(i: Int) -> AudioBuffer { get { p.pointee.mBuffers } nonmutating set { p.pointee.mBuffers = newValue } } }
