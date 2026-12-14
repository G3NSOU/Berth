import AppKit
import Darwin
import Foundation
import NetFS
import Security

/// 只带一句话说明的错误（Result 要求 Error 协议，String 不行）
struct Failure: Error {
    let message: String
    init(_ m: String) { message = m }
}

struct CmdResult {
    let rc: Int32
    let out: String
    let err: String
    var trimmed: String { (out.isEmpty ? err : out).trimmingCharacters(in: .whitespacesAndNewlines) }
}

enum Shell {
    /// 带超时的外部命令；stdin 关到 /dev/null，绝不产生交互卡死
    @discardableResult
    static func run(_ launch: String, _ args: [String], timeout: TimeInterval = 20, input: Data? = nil) -> CmdResult {
        let p = Process()
        var env = ProcessInfo.processInfo.environment
        for k in ["http_proxy", "https_proxy", "all_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY"] {
            env.removeValue(forKey: k)
        }
        p.environment = env
        p.executableURL = URL(fileURLWithPath: launch)
        p.arguments = args
        let op = Pipe(), ep = Pipe()
        p.standardOutput = op
        p.standardError = ep
        let stdin = input.map { _ in Pipe() }
        p.standardInput = stdin as Any? ?? FileHandle.nullDevice
        let box = DataBox()
        op.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if !d.isEmpty { box.append(d) }
        }
        ep.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if !d.isEmpty { box.appendErr(d) }
        }
        do { try p.run() } catch {
            return CmdResult(rc: -1, out: "", err: error.localizedDescription)
        }
        if let input, let stdin {
            try? stdin.fileHandleForWriting.write(contentsOf: input)
            try? stdin.fileHandleForWriting.close()
        }
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning {
            if Date() > deadline {
                p.terminate()
                Thread.sleep(forTimeInterval: 0.2)
                if p.isRunning { kill(p.processIdentifier, SIGKILL) }
                break
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        p.waitUntilExit()
        op.fileHandleForReading.readabilityHandler = nil
        ep.fileHandleForReading.readabilityHandler = nil
        box.append(op.fileHandleForReading.readDataToEndOfFile())
        box.appendErr(ep.fileHandleForReading.readDataToEndOfFile())
        return CmdResult(rc: p.terminationStatus,
                         out: String(data: box.data, encoding: .utf8) ?? "",
                         err: String(data: box.errData, encoding: .utf8) ?? "")
    }

    private final class DataBox: @unchecked Sendable {
        private let q = DispatchQueue(label: "berth.shell.box")
        private var _d = Data()
        private var _e = Data()
        var data: Data { q.sync { _d } }
        var errData: Data { q.sync { _e } }
        func append(_ d: Data) { q.sync { _d.append(d) } }
        func appendErr(_ d: Data) { q.sync { _e.append(d) } }
    }
}

/// statfs 里的定长 char 数组 → String（避免手写 256 元组类型）
func cstr<T>(_ tuple: T) -> String {
    withUnsafeBytes(of: tuple) { raw in
        guard let base = raw.bindMemory(to: CChar.self).baseAddress else { return "" }
        return String(cString: base)
    }
}

// MARK: - 钥匙串（只写当前 macOS 用户的登录钥匙串，永不提权）

enum Keychain {
    // The file-based login keychain may ask about an older app signature.
    // Report that as unavailable instead of showing UI during auto-reconnect.
    private static let nonInteractive: OSStatus = SecKeychainSetUserInteractionAllowed(false)

    private static func login() -> SecKeychain? {
        guard nonInteractive == errSecSuccess else { return nil }
        let path = NSHomeDirectory() + "/Library/Keychains/login.keychain-db"
        var keychain: SecKeychain?
        return SecKeychainOpen(path, &keychain) == errSecSuccess ? keychain : nil
    }

    private static func item(server: String, account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "Berth SMB " + SMBAddress.key(server),
         kSecAttrAccount as String: account]
    }

    static func store(server: String, account: String, password: String) -> OSStatus {
        guard let keychain = login() else { return errSecNoSuchKeychain }
        let data = Data(password.utf8)
        var query = item(server: server, account: account)
        query[kSecMatchSearchList as String] = [keychain]
        let updated = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if updated != errSecItemNotFound { return updated }
        var attributes = item(server: server, account: account)
        attributes[kSecUseKeychain as String] = keychain
        attributes[kSecValueData as String] = data
        return SecItemAdd(attributes as CFDictionary, nil)
    }

    static func password(server: String, account: String) -> String? {
        guard let keychain = login() else { return nil }
        var query = item(server: server, account: account)
        query[kSecMatchSearchList as String] = [keychain]
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func has(server: String, account: String) -> Bool {
        guard let keychain = login() else { return false }
        var query = item(server: server, account: account)
        query[kSecMatchSearchList as String] = [keychain]
        if SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess { return true }
        let legacy: [String: Any] = [kSecClass as String: kSecClassInternetPassword,
                                    kSecAttrServer as String: server,
                                    kSecAttrAccount as String: account,
                                    kSecMatchSearchList as String: [keychain]]
        return SecItemCopyMatching(legacy as CFDictionary, nil) == errSecSuccess
    }
}

// MARK: - 共享发现：严格以配置里的账号身份，服务端决定可见范围

struct ShareInfo: Equatable {
    let name: String
    let kind: String
    let comment: String
}

enum Discoverer {
    /// smbutil pads the name to 48 UTF-8 bytes and the type to 8 bytes.
    static func parse(_ text: String) -> [ShareInfo]? {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        guard let header = lines.firstIndex(where: {
            $0.range(of: #"^Share\s+Type\s+Comments"#, options: .regularExpression) != nil
        }), let footer = lines.lastIndex(where: {
            $0.range(of: #"^\d+ shares? listed\s*$"#, options: .regularExpression) != nil
        }), footer > header,
              let count = lines[footer].split(separator: " ").first.flatMap({ Int($0) }) else { return nil }

        let rows = lines[(header + 1)..<footer].filter { !$0.allSatisfy { $0 == "-" || $0.isWhitespace } }
        guard rows.count == count else { return nil }
        var shares: [ShareInfo] = []
        for row in rows {
            let bytes = Array(row.utf8)
            guard bytes.count >= 56 else { return nil }
            let start = String(decoding: bytes.prefix(48), as: UTF8.self)
            let type = String(decoding: bytes[48..<56], as: UTF8.self).trimmingCharacters(in: .whitespaces)
            if type == "Disk" {
                let name = start.trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { return nil }
                let comment = String(decoding: bytes.dropFirst(56), as: UTF8.self).trimmingCharacters(in: .whitespaces)
                shares.append(ShareInfo(name: name, kind: type, comment: comment))
            } else if !["Pipe", "Print", "Printer", "Device", "IPC", "Unknown"].contains(type) {
                // With a name longer than the column, the type follows the last name byte directly.
                // Decode the original byte slices to preserve characters spanning byte 48.
                let pattern = #"(Disk {4}|Print {3}|Printer |Pipe {4}|Device {2}|Unknown )"#
                let searchStart = row.utf8.index(row.utf8.startIndex, offsetBy: 48)
                let startIndex = row.indices.first(where: { $0 >= searchStart }) ?? row.endIndex
                guard let match = row.range(of: pattern, options: .regularExpression,
                                            range: startIndex..<row.endIndex) else { return nil }
                if row[match].hasPrefix("Disk") {
                    let name = String(row[..<match.lowerBound])
                    let comment = row[match.upperBound...].trimmingCharacters(in: .whitespaces)
                    shares.append(ShareInfo(name: name, kind: "Disk", comment: comment))
                }
            }
        }
        return shares
    }

    static func shares(server: String, account: String, password: String? = nil) -> Result<[ShareInfo], Failure> {
        guard let url = SMBAddress.url(server: server, account: account) else {
            return .failure(Failure("请检查 NAS 地址和账号"))
        }
        let target = String(url.absoluteString.dropFirst("smb:".count))
        let r: CmdResult
        if let password {
            guard !password.contains(where: \.isNewline), !password.contains("\0"),
                  password.utf8.count <= 128 else {
                return .failure(Failure("系统 SMB 工具无法从终端读取这种密码"))
            }
            // Apple's smbutil requires a TTY for its password prompt. Feed the
            // secret through a pipe and wait for the child to disable TTY echo.
            let script = #"""
            log_user 0
            set timeout 12
            fconfigure stdin -encoding utf-8
            set target [gets stdin]
            set secret [gets stdin]
            spawn -noecho /usr/bin/smbutil view -f $target
            match_max 65536
            expect {
                -re {Password for [^\r\n]*: $} { send -- "$secret\r"; unset secret; exp_continue -continue_timer }
                eof { puts -nonewline $expect_out(buffer); exit [lindex [wait] 3] }
                timeout { exit 124 }
            }
            """#
            r = Shell.run("/usr/bin/expect", ["-N", "-n", "-c", script],
                          timeout: 14, input: Data((target + "\n" + password + "\n").utf8))
        } else {
            r = Shell.run("/usr/bin/smbutil", ["view", "-N", target], timeout: 10)
            if r.rc != 0, let saved = Keychain.password(server: server, account: account) {
                return shares(server: server, account: account, password: saved)
            }
        }
        if r.rc != 0 {
            let output = (r.err + r.out).lowercased()
            if output.contains("authentication") || output.contains("permission denied") {
                return .failure(Failure("无法以这个 NAS 账号登录，请在设置中核对账号和密码"))
            }
            return .failure(Failure("等不到 NAS 的共享列表，请检查网络和 NAS 是否在线"))
        }
        guard let shares = parse(r.out) else {
            return .failure(Failure("共享列表返回不完整，稍后重新核对"))
        }
        return .success(shares)
    }
}

// MARK: - 挂载表 / 健康 / 挂载动作

enum ProbeResult: Equatable {
    case ok
    case blocked
    case missing(errno: Int32)
}

struct MountEntry {
    let from: String
    let to: String
    let fstype: String
}

struct SMBMountScope {
    let account: String
    let servers: Set<String>

    init(server: String, account: String, aliases: Set<String> = []) {
        self.account = account
        servers = aliases.union([SMBAddress.key(server)])
    }

    func share(in entry: MountEntry) -> String? {
        guard entry.fstype == "smbfs", entry.from.hasPrefix("//"),
              let url = URLComponents(string: "smb:" + entry.from),
              let user = url.user,
              user.caseInsensitiveCompare(account) == .orderedSame,
              let host = url.percentEncodedHost, !host.isEmpty else { return nil }
        let authority = host + (url.port.map { ":\($0)" } ?? "")
        guard servers.contains(SMBAddress.key(authority)), url.percentEncodedPath.hasPrefix("/") else { return nil }
        return String(url.percentEncodedPath.dropFirst()).removingPercentEncoding
    }

    func path(forShare share: String, in table: [MountEntry]) -> String? {
        table.first { self.share(in: $0)?.caseInsensitiveCompare(share) == .orderedSame }?.to
    }
}

enum Mounts {
    private static let tableLock = NSLock()

    static func table() -> [MountEntry] {
        tableLock.lock()
        defer { tableLock.unlock() }
        var entries: UnsafeMutablePointer<statfs>?
        let count = getmntinfo(&entries, MNT_NOWAIT)
        guard count > 0, let entries else { return [] }
        return (0..<Int(count)).map { index in
            let entry = entries[index]
            return MountEntry(from: cstr(entry.f_mntfromname), to: cstr(entry.f_mntonname),
                              fstype: cstr(entry.f_fstypename))
        }
    }

    static func mount(server: String, account: String, spec: VolumeSpec, target: String,
                      scope: SMBMountScope) -> String {
        guard let url = SMBAddress.url(server: server, account: account, share: spec.share) else {
            return "NAS 地址或共享名无法编码"
        }
        let entries = table()
        if scope.path(forShare: spec.share, in: entries) != nil { return "" }
        var mountPath: URL?
        let openOptions: NSMutableDictionary = ["UIOption": "NoUI"]
        let options: NSMutableDictionary = ["SoftMount": false, "OpenURLMount": true]
        if spec.hidden {
            guard !entries.contains(where: { $0.to == target }) else { return "私有挂载路径已被其他卷占用" }
            do {
                try FileManager.default.createDirectory(atPath: target, withIntermediateDirectories: true)
                let values = try URL(fileURLWithPath: target).resourceValues(forKeys: [.isSymbolicLinkKey])
                guard values.isSymbolicLink != true,
                      try FileManager.default.contentsOfDirectory(atPath: target).isEmpty else {
                    return "私有挂载路径需要是空目录"
                }
            } catch {
                return "无法准备私有挂载目录"
            }
            mountPath = URL(fileURLWithPath: target, isDirectory: true)
            options["MountAtMountDir"] = true
            options["MountFlags"] = MNT_DONTBROWSE
        } else {
            var info = stat()
            guard lstat(target, &info) != 0, errno == ENOENT else {
                return "挂载路径已被占用，请检查 \(target)"
            }
        }
        let done = DispatchSemaphore(value: 0)
        let password = Keychain.password(server: server, account: account)
        var request: AsyncRequestID?
        var status: Int32 = 0
        let submitted = NetFSMountURLAsync(url as CFURL, mountPath.map { $0 as CFURL }, nil,
                                          password.map { $0 as CFString },
                                          openOptions as CFMutableDictionary, options as CFMutableDictionary,
                                          &request, .global(qos: .utility)) { rc, _, _ in
            status = rc
            done.signal()
        }
        if submitted != 0 { return mountError(submitted) }
        if done.wait(timeout: .now() + 15) == .timedOut {
            if let request { NetFSMountURLCancel(request) }
            return "SMB 挂载超时，稍后重试"
        }
        return status == 0 ? "" : mountError(status)
    }

    private static func mountError(_ status: Int32) -> String {
        switch status {
        case ENOENT, ENODEV, -5998, -6003: return "NAS 未提供该共享，请核对当前共享名和权限"
        case EACCES, EPERM, EAUTH, -128, -5999: return "SMB 登录或授权失败，请在设置中核对账号和密码"
        case ETIMEDOUT, EHOSTUNREACH, ENETUNREACH, ECONNREFUSED: return "NAS 的 SMB 服务暂不可达，稍后重试"
        case EEXIST, EBUSY: return "共享或挂载路径已被占用"
        default: return "SMB 挂载失败（系统代码 \(status)）"
        }
    }

    static func unmount(path: String) -> String {
        if path.hasPrefix("/Volumes/") {
            let r = Shell.run("/usr/sbin/diskutil", ["unmount", path], timeout: 20)
            return r.rc == 0 ? "" : r.trimmed
        }
        let r = Shell.run("/sbin/umount", [path], timeout: 20)
        return r.rc == 0 ? "" : r.trimmed
    }

    /// 探针：只做内核本地的 statfs/lstat（不 readdir、不发网络请求），
    /// 因此不会因为共享目录大或首次访问慢而误判；仍放后台线程 + 超时兜底。
    static func probe(path: String, timeout: TimeInterval) -> ProbeResult {
        let sem = DispatchSemaphore(value: 0)
        var result = ProbeResult.blocked
        DispatchQueue.global(qos: .utility).async {
            var st = statfs()
            if statfs(path, &st) != 0 {
                result = .missing(errno: errno)
            } else {
                var sb = stat()
                if lstat(path, &sb) != 0 {
                    result = .missing(errno: errno)
                } else {
                    result = .ok
                }
            }
            sem.signal()
        }
        if sem.wait(timeout: .now() + timeout) == .timedOut { return .blocked }
        return result
    }

    static func portOpen(_ host: String, _ port: Int, _ timeout: TimeInterval = 2) -> Bool {
        Shell.run("/usr/bin/nc", ["-z", "-G", String(Int(timeout)), host, String(port)],
                  timeout: timeout + 3).rc == 0
    }
}

// MARK: - NAS 侧打印队列：走 IPP（CUPS 网页界面通常是关的，抓 HTML 不可靠）

struct NasQueue {
    let name: String
    let state: String
    let device: String
    var ipp: String { "ipp://\(ConfigStore.shared.config.server):631/printers/\(name)" }
}

enum NasPrinters {
    /// CUPS 每个队列的属性块顺序固定：printer-state → printer-uri-supported → printer-name → device-uri
    static func parse(_ text: String) -> [NasQueue] {
        var out: [NasQueue] = []
        var name: String?
        var state = ""
        for raw in text.split(separator: "\n") {
            let l = raw.trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("printer-state (enum)") { state = value(l) ?? ""; continue }
            if l.hasPrefix("printer-name (nameWithoutLanguage)") { name = value(l); continue }
            if l.hasPrefix("device-uri (uri)") {
                if let n = name, !n.isEmpty {
                    out.append(NasQueue(name: n, state: pretty(state), device: value(l) ?? ""))
                }
                name = nil; state = ""
            }
        }
        return out
    }

    private static func value(_ line: String) -> String? {
        guard let r = line.range(of: " = ") else { return nil }
        return String(line[r.upperBound...]).trimmingCharacters(in: .whitespaces)
    }

    private static func pretty(_ s: String) -> String {
        switch s {
        case "idle": return "空闲"
        case "processing": return "打印中"
        case "stopped": return "已停止"
        default: return s.isEmpty ? "未知" : s
        }
    }

    static func fetch(server: String) -> Result<[NasQueue], Failure> {
        let test = "/usr/share/cups/ipptool/get-printers.test"
        guard FileManager.default.fileExists(atPath: test) else {
            return .failure(Failure("系统里找不到 ipptool 的测试文件"))
        }
        let r = Shell.run("/usr/bin/ipptool", ["-t", "-v", "-T", "5", "ipp://\(server):631/printers/", test],
                          timeout: 12)
        if r.rc != 0 || !r.out.contains("printer-name") {
            if r.out.contains("unable to connect") || r.err.contains("Unable to connect") {
                return .failure(Failure("NAS 的 631 端口不可达"))
            }
            return .failure(Failure("IPP 查询失败或 NAS 上没有队列"))
        }
        return .success(parse(r.out))
    }

    // MARK: 本机侧（lpadmin 在本机管理员账号下无需 sudo，实测可用）

    /// 本机已有队列名：lpstat -e 输出与系统语言无关，一行一个
    static func localNames() -> [String] {
        let r = Shell.run("/usr/bin/lpstat", ["-e"], timeout: 8)
        return r.rc == 0 ? r.out.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                            .filter { !$0.isEmpty } : []
    }

    /// 本机默认打印机（取"系统默认目的位置：X"里冒号后的值；拿不到就返回空）
    static func localDefault() -> String {
        let r = Shell.run("/usr/bin/lpstat", ["-d"], timeout: 8)
        guard let cut = r.out.range(of: "：") ?? r.out.range(of: ":") else { return "" }
        return String(r.out[cut.upperBound...]).trimmingCharacters(in: .whitespaces)
    }

    /// CUPS 队列名只接受可打印 ASCII，空格一律拒绝
    static func safeName(_ s: String) -> String {
        var out = ""
        for ch in s.unicodeScalars {
            let ok = (ch.value >= 0x21 && ch.value <= 0x7E) || ch.value > 0x2000
            out.append(ok ? Character(ch) : Character(" "))
        }
        out = out.trimmingCharacters(in: .whitespaces)
        return out.replacingOccurrences(of: " ", with: "-")
    }

    /// 本机是否已有同名队列（Bonjour 自动发现的也算）
    static func alreadyBound(_ name: String) -> Bool {
        let local = localNames()
        return local.contains(name) || local.contains(safeName(name))
    }

    /// 把 NAS 上的队列映射到本机；同名队列已存在（含 Bonjour 自动发现的）就不重复建
    static func connect(name: String, server: String) -> String {
        let q = safeName(name)
        if q.isEmpty { return "队列名为空" }
        if alreadyBound(name) { return "" }
        let r = Shell.run("/usr/bin/lpadmin",
                          ["-p", q, "-E", "-v", "ipp://\(server):631/printers/\(name)", "-m", "everywhere"],
                          timeout: 25)
        if r.rc != 0 { return r.trimmed }
        Log.write("已连接飞牛打印机：\(q) -> ipp://\(server):631/printers/\(name)")
        return ""
    }

    static func setDefault(_ name: String) -> String {
        let r = Shell.run("/usr/bin/lpadmin", ["-d", name], timeout: 15)
        if r.rc != 0 { return r.trimmed }
        Log.write("本机默认打印机已设为：\(name)")
        return ""
    }

    static func forget(_ name: String) -> String {
        let r = Shell.run("/usr/bin/lpadmin", ["-x", name], timeout: 15)
        if r.rc != 0 { return r.trimmed }
        Log.write("已移除本机队列：\(name)")
        return ""
    }
}

// MARK: - 日志（200KB 轮转，无常驻线程）

enum Log {
    static var file: URL { ConfigStore.shared.root.appendingPathComponent("berth.log") }

    static func write(_ msg: String) {
        let line = "\(Short.date.string(from: Date())) \(msg)\n"
        guard let d = line.data(using: .utf8) else { return }
        let fm = FileManager.default
        let size = (try? fm.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        if fm.fileExists(atPath: file.path), let h = try? FileHandle(forWritingTo: file) {
            defer { try? h.close() }
            if (try? h.seekToEnd()) != nil {
                if size > 200_000 {
                    let old = ConfigStore.shared.root.appendingPathComponent("berth.log.old")
                    try? FileManager.default.removeItem(at: old)
                    try? FileManager.default.moveItem(at: file, to: old)
                    try? d.write(to: file)
                    return
                }
                try? h.write(contentsOf: d)
                return
            }
        }
        try? d.write(to: file)
    }
}

enum AppKitMemory {
    /// 空闲时把可回收的分配还给系统（常驻进程的内存地板值主要看这里）
    static func relief() {
        #if canImport(Darwin)
        _ = malloc_zone_pressure_relief(nil, 0)
        #endif
    }
}

enum Short {
    static let date: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()
}
