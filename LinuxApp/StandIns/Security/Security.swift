// An in-memory keychain with the real semantics the app relies on: one password per service and account.
@_exported import CoreGraphics
public typealias OSStatus = Int32
public let errSecSuccess: OSStatus = 0, errSecItemNotFound: OSStatus = -25300, errSecDuplicateItem: OSStatus = -25299, errSecInteractionNotAllowed: OSStatus = -25308
public let errSecParam: OSStatus = -50
public let kSecClass = "class" as NSString, kSecClassGenericPassword = "genp" as NSString, kSecAttrService = "svce" as NSString, kSecAttrAccount = "acct" as NSString
public let kSecValueData = "v_Data" as NSString, kSecReturnData = "r_Data" as NSString, kSecMatchLimit = "m_Limit" as NSString, kSecMatchLimitOne = "one" as NSString
public let kSecAttrAccessible = "pdmn" as NSString, kSecAttrAccessibleWhenUnlockedThisDeviceOnly = "aku" as NSString, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly = "cku" as NSString
public let kSecAttrSynchronizable = "sync" as NSString, kSecAttrAccessGroup = "agrp" as NSString, kSecReturnAttributes = "r_Attributes" as NSString, kSecMatchLimitAll = "all" as NSString
public let kCFBooleanTrue: NSNumber! = true, kCFBooleanFalse: NSNumber! = false
nonisolated(unsafe) private var items: [String: Data] = [:]
private let lock = NSLock()
private func text(_ d: NSDictionary, _ k: NSString) -> String { d.object(forKey: k).map { "\($0)" } ?? (d as? [String: Any])?[k as String].map { "\($0)" } ?? "" }
private func data(_ d: NSDictionary) -> Data? { (d.object(forKey: kSecValueData) as? Data) ?? (d as? [String: Any])?["v_Data"] as? Data }
private func key(_ d: NSDictionary) -> String { text(d, kSecAttrService) + "\u{0}" + text(d, kSecAttrAccount) }
public func SecItemAdd(_ q: NSDictionary, _ r: UnsafeMutablePointer<AnyObject?>?) -> OSStatus {
    lock.lock(); defer { lock.unlock() }
    guard items[key(q)] == nil else { return errSecDuplicateItem }
    items[key(q)] = data(q) ?? Data(); return errSecSuccess
}
public func SecItemUpdate(_ q: NSDictionary, _ a: NSDictionary) -> OSStatus {
    lock.lock(); defer { lock.unlock() }
    guard items[key(q)] != nil else { return errSecItemNotFound }
    if let d = data(a) { items[key(q)] = d }; return errSecSuccess
}
public func SecItemDelete(_ q: NSDictionary) -> OSStatus {
    lock.lock(); defer { lock.unlock() }
    if text(q, kSecAttrAccount).isEmpty {
        let s = text(q, kSecAttrService) + "\u{0}", hit = items.keys.filter { $0.hasPrefix(s) }
        hit.forEach { items[$0] = nil }; return hit.isEmpty ? errSecItemNotFound : errSecSuccess
    }
    return items.removeValue(forKey: key(q)) == nil ? errSecItemNotFound : errSecSuccess
}
public func SecItemCopyMatching(_ q: NSDictionary, _ r: UnsafeMutablePointer<AnyObject?>?) -> OSStatus {
    lock.lock(); defer { lock.unlock() }
    guard let d = items[key(q)] else { return errSecItemNotFound }
    r?.pointee = d as NSData; return errSecSuccess
}
public final class SecRandomRef: Sendable { init() {} }
public let kSecRandomDefault: SecRandomRef? = nil
public func SecRandomCopyBytes(_ r: SecRandomRef?, _ n: Int, _ p: UnsafeMutableRawPointer) -> Int32 {
    var g = SystemRandomNumberGenerator()
    for i in 0..<n { p.storeBytes(of: UInt8.random(in: 0...255, using: &g), toByteOffset: i, as: UInt8.self) }
    return 0
}
