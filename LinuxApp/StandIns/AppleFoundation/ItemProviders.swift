// Parts of Apple's Foundation that Linux's Foundation doesn't have.
@_exported import Foundation
@_exported import FoundationNetworking
@_exported import FoundationXML
@_exported import UniformTypeIdentifiers
@_exported import Combine
import AppleOnly
public let NSUserActivityTypeBrowsingWeb = "NSUserActivityTypeBrowsingWeb"
open class NSUserActivity: NSObject, @unchecked Sendable { public init(activityType: String) { self.activityType = activityType }; public let activityType: String; open var webpageURL: URL?, title: String?, userInfo: [AnyHashable: Any]?, isEligibleForHandoff = false, isEligibleForSearch = false; open func becomeCurrent() {}; open func invalidate() {} }
// MARK: Item providers, file coordination (Foundation on Apple)
public protocol NSItemProviderReading: NSObjectProtocol {}
public protocol NSItemProviderWriting: NSObjectProtocol {}
extension NSString: NSItemProviderWriting, NSItemProviderReading {}
extension NSURL: NSItemProviderWriting, NSItemProviderReading {}
public enum NSItemProviderRepresentationVisibility: Int, Sendable { case all, team, group, ownProcess }
public struct NSItemProviderFileOptions: OptionSet, Sendable { public let rawValue: Int; public init(rawValue: Int) { self.rawValue = rawValue }; public static let openInPlace = Self(rawValue: 1) }
/// Hands back what was registered, as the real one does inside one process.
open class NSItemProvider: NSObject, @unchecked Sendable {
    public typealias LoadHandler = (@Sendable (Data?, Error?) -> Void) -> Progress?
    private var loaders: [(String, (@escaping @Sendable (Data?, Error?) -> Void) -> Void)] = []
    private var files: [String: (@escaping @Sendable (URL?, Bool, Error?) -> Void) -> Void] = [:]
    private var item: NSSecureCoding?
    private var items: [(String, (((NSSecureCoding?, Error?) -> Void)?, AnyClass?, [AnyHashable: Any]?) -> Void)] = []
    private var itemType: String?
    open var suggestedName: String?
    public override init() {}
    public init(item: NSSecureCoding?, typeIdentifier: String?) { super.init(); self.item = item; itemType = typeIdentifier; if let t = typeIdentifier { loaders.append((t, { $0((item as? NSData) as Data?, nil) })) } }
    public init(object: NSItemProviderWriting) { super.init(); let (t, d): (String, Data) = (object as? NSURL).map { ("public.url", Data(($0.absoluteString ?? "").utf8)) } ?? ("public.utf8-plain-text", Data("\(object)".utf8)); loaders.append((t, { $0(d, nil) })) }
    public init?(contentsOf u: URL!) { super.init(); suggestedName = u.lastPathComponent; let t = UTType(filenameExtension: u.pathExtension)?.identifier ?? "public.data"; loaders.append((t, { h in h(try? Data(contentsOf: u), nil) })); files[t] = { $0(u, true, nil) } }
    open var registeredTypeIdentifiers: [String] { items.map(\.0) + loaders.map(\.0) + files.keys.filter { k in !loaders.contains { $0.0 == k } } }
    open var registeredContentTypes: [UTType] { registeredTypeIdentifiers.compactMap { UTType($0) } }
    open func hasItemConformingToTypeIdentifier(_ t: String) -> Bool { registeredTypeIdentifiers.contains { $0 == t || UTType($0)!.conforms(to: UTType(t)!) } }
    open func canLoadObject(ofClass: NSItemProviderReading.Type) -> Bool { false }
    open func canLoadObject<T>(ofClass: T.Type) -> Bool { AppleOnly.touch("NSItemProvider objects"); return false }
    @discardableResult open func loadObject(ofClass: NSItemProviderReading.Type, completionHandler: @escaping @Sendable (NSItemProviderReading?, Error?) -> Void) -> Progress { AppleOnly.touch("NSItemProvider objects"); completionHandler(nil, CocoaError(.featureUnsupported)); return Progress(totalUnitCount: 1) }
    @discardableResult open func loadObject<T>(ofClass: T.Type, completionHandler: @escaping @Sendable (T?, Error?) -> Void) -> Progress { AppleOnly.touch("NSItemProvider objects"); completionHandler(nil, CocoaError(.featureUnsupported)); return Progress(totalUnitCount: 1) }
    private func find(_ t: String) -> String? { registeredTypeIdentifiers.first { $0 == t } ?? registeredTypeIdentifiers.first { UTType($0)!.conforms(to: UTType(t)!) } }
    @discardableResult open func loadDataRepresentation(forTypeIdentifier t: String, completionHandler h: @escaping @Sendable (Data?, Error?) -> Void) -> Progress { if let k = find(t), let l = loaders.first(where: { $0.0 == k }) { l.1(h) } else if let k = find(t), let f = files[k] { f { u, _, e in h(u.flatMap { try? Data(contentsOf: $0) }, e) } } else { h(nil, CocoaError(.fileNoSuchFile)) }; return Progress(totalUnitCount: 1) }
    @discardableResult open func loadFileRepresentation(forTypeIdentifier t: String, completionHandler h: @escaping @Sendable (URL?, Error?) -> Void) -> Progress {
        if let k = find(t), let f = files[k] { f { u, _, e in h(u, e) } } else { loadDataRepresentation(forTypeIdentifier: t) { d, e in
            guard let d else { return h(nil, e) }
            let u = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + (UTType(t)?.preferredFilenameExtension ?? "data")); try? d.write(to: u); h(u, nil); try? FileManager.default.removeItem(at: u) } }
        return Progress(totalUnitCount: 1) }
    @discardableResult open func loadInPlaceFileRepresentation(forTypeIdentifier t: String, completionHandler h: @escaping @Sendable (URL?, Bool, Error?) -> Void) -> Progress { loadFileRepresentation(forTypeIdentifier: t) { h($0, false, $1) } }
    open func loadItem(forTypeIdentifier t: String, options: [AnyHashable: Any]? = nil) async throws -> NSSecureCoding { nonisolated(unsafe) var found: NSSecureCoding?; await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in loadItem(forTypeIdentifier: t, options: options) { v, _ in found = v; c.resume() } }; if let found { return found }; throw CocoaError(.fileNoSuchFile) }
    open func loadItem(forTypeIdentifier t: String, options: [AnyHashable: Any]? = nil, completionHandler h: (@Sendable (NSSecureCoding?, Error?) -> Void)?) {
        if let i = items.first(where: { $0.0 == t }) ?? items.first(where: { UTType($0.0)!.conforms(to: UTType(t)!) }) { i.1({ h?($0, $1) }, nil, options) }
        else if let item, itemType == nil || find(t) == itemType { h?(item, nil) }
        else if find(t) != nil { if let k = find(t), let f = files[k] { f { u, _, e in h?(u.map { NSURL(string: $0.absoluteString)! }, e) } } else { loadDataRepresentation(forTypeIdentifier: t) { d, e in h?(UTType(t) == .url || UTType(t) == .fileURL ? d.flatMap { NSURL(string: String(decoding: $0, as: UTF8.self)) } : d.map { NSData(data: $0) }, e) } } }
        else { h?(nil, CocoaError(.fileNoSuchFile)) }
    }
    open func registerDataRepresentation(forTypeIdentifier t: String, visibility: NSItemProviderRepresentationVisibility, loadHandler: @escaping @Sendable (@escaping @Sendable (Data?, Error?) -> Void) -> Progress?) { loaders.append((t, { _ = loadHandler($0) })) }
    open func registerFileRepresentation(forTypeIdentifier t: String, fileOptions: NSItemProviderFileOptions = [], visibility: NSItemProviderRepresentationVisibility, loadHandler: @escaping @Sendable (@escaping @Sendable (URL?, Bool, Error?) -> Void) -> Progress?) { files[t] = { _ = loadHandler($0) } }
    open func registerObject(_ o: NSItemProviderWriting, visibility: NSItemProviderRepresentationVisibility) {}
    open func registerObject(ofClass: NSItemProviderWriting.Type, visibility: NSItemProviderRepresentationVisibility, loadHandler: @escaping @Sendable (@escaping @Sendable (NSItemProviderWriting?, Error?) -> Void) -> Progress?) {}
    open func registerItem(forTypeIdentifier t: String, loadHandler: @escaping (((NSSecureCoding?, Error?) -> Void)?, AnyClass?, [AnyHashable: Any]?) -> Void) { items.append((t, loadHandler)) }
}
open class NSExtensionItem: NSObject { open var attachments: [NSItemProvider]?, attributedTitle: NSAttributedString?, attributedContentText: NSAttributedString?, userInfo: [AnyHashable: Any]? }
open class NSExtensionContext: NSObject { open var inputItems: [Any] { [] }; open func completeRequest(returningItems: [Any]?, completionHandler: ((Bool) -> Void)? = nil) {}; open func cancelRequest(withError: Error) {}; open func open(_ u: URL, completionHandler: ((Bool) -> Void)? = nil) {} }
public protocol NSFilePresenter: NSObjectProtocol {}
/// One process, so the access is simply granted.
open class NSFileCoordinator: NSObject {
    public struct ReadingOptions: OptionSet, Sendable { public let rawValue: UInt; public init(rawValue: UInt) { self.rawValue = rawValue }; public static let withoutChanges = Self(rawValue: 1), resolvesSymbolicLink = Self(rawValue: 2), forUploading = Self(rawValue: 8), immediatelyAvailableMetadataOnly = Self(rawValue: 4) }
    public struct WritingOptions: OptionSet, Sendable { public let rawValue: UInt; public init(rawValue: UInt) { self.rawValue = rawValue }; public static let forDeleting = Self(rawValue: 1), forMoving = Self(rawValue: 2), forMerging = Self(rawValue: 4), forReplacing = Self(rawValue: 8) }
    public init(filePresenter: NSFilePresenter? = nil) {}
    open func coordinate(readingItemAt u: URL, options: ReadingOptions = [], error: UnsafeMutablePointer<NSError?>?, byAccessor: (URL) -> Void) { byAccessor(u) }
    open func coordinate(writingItemAt u: URL, options: WritingOptions = [], error: UnsafeMutablePointer<NSError?>?, byAccessor: (URL) -> Void) { byAccessor(u) }
    open func coordinate(readingItemAt u: URL, options r: ReadingOptions = [], writingItemAt w: URL, options o: WritingOptions = [], error: UnsafeMutablePointer<NSError?>?, byAccessor: (URL, URL) -> Void) { byAccessor(u, w) }
    open func cancel() {}
}

