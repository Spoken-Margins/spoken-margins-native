@_exported import Glibc

// Memory and process reads that only Apple's kernel answers: each says it failed, which the app already handles.
public typealias mach_msg_type_number_t = UInt32; public typealias natural_t = UInt32; public typealias integer_t = Int32; public typealias kern_return_t = Int32; public typealias task_flavor_t = UInt32
public struct task_vm_info_data_t { public var phys_footprint: UInt64 = 0, resident_size: UInt64 = 0, limit_bytes_remaining: UInt64 = 0; public init() {} }
public let TASK_VM_INFO: Int32 = 22, KERN_SUCCESS: Int32 = 0, mach_task_self_: UInt32 = 0
public func task_info(_ t: UInt32, _ f: UInt32, _ p: UnsafeMutablePointer<Int32>, _ c: UnsafeMutablePointer<UInt32>) -> Int32 { 5 }
public func os_proc_available_memory() -> Int { 0 }
public struct kinfo_proc { public struct P { public struct U { public var __p_starttime = timeval() }; public var p_un = U() }; public var kp_proc = P(); public init() {} }
public let CTL_KERN: Int32 = 1, KERN_PROC: Int32 = 14, KERN_PROC_PID: Int32 = 1
public func sysctl(_ n: UnsafeMutablePointer<Int32>?, _ c: UInt32, _ o: UnsafeMutableRawPointer?, _ s: UnsafeMutablePointer<Int>?, _ i: UnsafeMutableRawPointer?, _ l: Int) -> Int32 { -1 }
