import Foundation

// ---------- Frame animation patch: what a process was started with ----------

/// The --user-data-dir a process was started with (a Chromium or Electron app's data folder), standardised, or nil if
/// none.
func userDataDir(of pid: pid_t) -> String? {
    let args = processArguments(pid) ?? []
    for (index, arg) in args.enumerated() {
        var path: String? = nil
        if arg.hasPrefix("--user-data-dir=") {
            path = String(arg.dropFirst("--user-data-dir=".count))
        } else if arg == "--user-data-dir", index + 1 < args.count {
            path = args[index + 1]
        }
        if let path, !path.isEmpty { return URL(fileURLWithPath: path).standardizedFileURL.path }
    }
    return nil
}

/// A process's arguments, as the kernel keeps them (argv[0] first). nil if it won't say (another user's process).
func processArguments(_ pid: pid_t) -> [String]? {
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard unsafe sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
    var buffer = [UInt8](repeating: 0, count: size)
    guard unsafe sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return nil }
    // The argument count, the executable's path, padding, then the arguments, each ending in a zero byte.
    let argc = Int(Int32(buffer[0]) | Int32(buffer[1]) << 8 | Int32(buffer[2]) << 16 | Int32(buffer[3]) << 24)
    var index = 4
    while index < size, buffer[index] != 0 { index += 1 }
    while index < size, buffer[index] == 0 { index += 1 }
    var args: [String] = []
    while args.count < argc, index < size {
        let start = index
        while index < size, buffer[index] != 0 { index += 1 }
        args.append(String(decoding: buffer[start ..< index], as: UTF8.self))
        index += 1
    }
    return args
}
