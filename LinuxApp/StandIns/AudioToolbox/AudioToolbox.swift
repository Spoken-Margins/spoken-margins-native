@_exported import CoreMedia
import AppleOnly
public typealias OSType = UInt32; public typealias AudioFormatID = UInt32; public typealias AudioFileTypeID = UInt32; public typealias AudioFileID = OpaquePointer; public typealias AudioFilePropertyID = UInt32
public typealias ExtAudioFileRef = OpaquePointer
public let kAudioFormatMPEG4AAC_HE: AudioFormatID = 0x61616368, kAudioFormatMPEG4AAC: AudioFormatID = 0x61616320, kAudioFormatLinearPCM: AudioFormatID = 0x6C70636D, kAudioFormatMPEGLayer3: AudioFormatID = 0x2E6D7033, kAudioFormatAppleLossless: AudioFormatID = 0x616C6163
public let kAudioFilePropertyFileFormat: AudioFilePropertyID = 0x66666D74, kAudioFileMP3Type: AudioFileTypeID = 0x4D504733, kAudioFileM4AType: AudioFileTypeID = 0x6D346166, kAudioFileMPEG4Type: AudioFileTypeID = 0x6D703466, kAudioFileWAVEType: AudioFileTypeID = 0x57415645, kAudioFileCAFType: AudioFileTypeID = 0x63616666
public enum AudioFilePermissions: Int8, Sendable { case readPermission = 1, writePermission, readWritePermission }
public func AudioFileOpenURL(_ u: NSURL, _ p: AudioFilePermissions, _ t: AudioFileTypeID, _ o: UnsafeMutablePointer<AudioFileID?>) -> Int32 { AppleOnly.touch("AudioFile"); return -1 }
public func AudioFileGetProperty(_ f: AudioFileID, _ p: AudioFilePropertyID, _ s: UnsafeMutablePointer<UInt32>, _ o: UnsafeMutableRawPointer) -> Int32 { -1 }
@discardableResult public func AudioFileClose(_ f: AudioFileID) -> Int32 { 0 }
public typealias SystemSoundID = UInt32
public func AudioServicesPlaySystemSound(_ s: SystemSoundID) {}
public let noErr: Int32 = 0, kAudioFilePropertyEstimatedDuration: AudioFilePropertyID = 0x65647572
