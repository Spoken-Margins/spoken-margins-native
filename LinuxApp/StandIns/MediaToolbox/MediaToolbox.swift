@_exported import CoreMedia
public final class MTAudioProcessingTap {}
public typealias MTAudioProcessingTapFlags = UInt32; public typealias MTAudioProcessingTapCreationFlags = UInt32
public let kMTAudioProcessingTapFlag_EndOfStream: UInt32 = 0x200, kMTAudioProcessingTapFlag_StartOfStream: UInt32 = 0x100, kCFAllocatorDefault: NSObject? = nil
public let kMTAudioProcessingTapCreationFlag_PostEffects: UInt32 = 2, kMTAudioProcessingTapCreationFlag_PreEffects: UInt32 = 1, kMTAudioProcessingTapCallbacksVersion_0: Int32 = 0
public struct MTAudioProcessingTapCallbacks {
    public init(version: Int32, clientInfo: UnsafeMutableRawPointer?, init: ((MTAudioProcessingTap, UnsafeMutableRawPointer?, UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> Void)?, finalize: ((MTAudioProcessingTap) -> Void)?, prepare: ((MTAudioProcessingTap, CMItemCount, UnsafePointer<AudioStreamBasicDescription>) -> Void)?, unprepare: ((MTAudioProcessingTap) -> Void)?, process: @escaping (MTAudioProcessingTap, CMItemCount, MTAudioProcessingTapFlags, UnsafeMutablePointer<AudioBufferList>, UnsafeMutablePointer<CMItemCount>, UnsafeMutablePointer<MTAudioProcessingTapFlags>) -> Void) {}
}
public func MTAudioProcessingTapCreate(_ a: Any?, _ c: UnsafePointer<MTAudioProcessingTapCallbacks>, _ f: UInt32, _ o: UnsafeMutablePointer<MTAudioProcessingTap?>) -> Int32 { -1 }
public func MTAudioProcessingTapGetStorage(_ t: MTAudioProcessingTap) -> UnsafeMutableRawPointer { UnsafeMutableRawPointer(bitPattern: 8)! }
public func MTAudioProcessingTapGetSourceAudio(_ t: MTAudioProcessingTap, _ n: CMItemCount, _ b: UnsafeMutablePointer<AudioBufferList>, _ f: UnsafeMutablePointer<UInt32>?, _ r: UnsafeMutablePointer<CMTimeRange>?, _ o: UnsafeMutablePointer<CMItemCount>?) -> Int32 { -1 }
