import Darwin
import Foundation

/// 单个共享的连接意图
struct VolumeSpec: Codable, Equatable {
    var share: String        // 服务端真实共享名（大小写与空格按原样）
    var hidden: Bool = false // true=挂到 App 私有目录（不出现在 /Volumes 与桌面）
    var enabled: Bool = true
}

struct Config: Codable {

    var server: String = ""
    var account: String = ""      // NAS 侧账号，仅用于 smbutil/mount 的 URL 身份
    var volumes: [VolumeSpec] = []
    var intervalSeconds: Int = 30
    var healthSeconds: Int = 180
    var autoSubscribeNew: Bool = false
    var autoConnectPrinters: Bool = false
    /// 默认关：探针超时有多种原因，未经你同意不强拆挂载
    var autoRepairDeadMounts: Bool = false
    /// share ->  unix 时间戳，表示"这段时间内不要自动重挂"（用户手动弹出时用）
    var pausedUntil: [String: Double] = [:]
}

final class ConfigStore {
    static let shared = ConfigStore()
    private let fm = FileManager.default
    private let lock = NSLock()
    private var current = Config()

    var config: Config {
        lock.lock()
        defer { lock.unlock() }
        load()
        return current
    }

    let root: URL
    var mountsDir: URL { root.appendingPathComponent("mounts", isDirectory: true) }
    private var file: URL { root.appendingPathComponent("config.json") }

    private init() {
        // BERTH_DIR 只用于测试（例如用另一个账号跑一遍），平时不设置
        let env = (ProcessInfo.processInfo.environment["BERTH_DIR"] ?? "").trimmingCharacters(in: .whitespaces)
        let base: URL = env.isEmpty
            ? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
                .appendingPathComponent("Berth", isDirectory: true)
            : URL(fileURLWithPath: (env as NSString).expandingTildeInPath)
        root = base
        try? fm.createDirectory(at: base, withIntermediateDirectories: true)
        try? fm.createDirectory(at: mountsDir, withIntermediateDirectories: true)
        load()
    }

    private func load() {
        guard let data = try? Data(contentsOf: file),
              let decoded = try? JSONDecoder().decode(Config.self, from: data) else { return }
        current = decoded
    }

    @discardableResult
    func update(_ block: (inout Config) -> Void) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let fd = open(root.appendingPathComponent("config.lock").path, O_CREAT | O_RDWR | O_CLOEXEC,
                      S_IRUSR | S_IWUSR)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { return false }
        load()
        var next = current
        block(&next)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(next).write(to: file, options: .atomic)
            current = next
            return true
        } catch {
            return false
        }
    }

    /// 显示名：服务端共享名原样
    func mountPoint(for v: VolumeSpec) -> String {
        let safe: String
        if v.share.isEmpty || v.share == "." || v.share == ".." {
            safe = "%" + v.share
        } else {
            safe = v.share.replacingOccurrences(of: "/", with: "_")
        }
        return v.hidden
            ? mountsDir.appendingPathComponent(safe).path
            : "/Volumes/" + safe
    }
}

/// 运行期状态（不持久化）
struct VolumeState {
    var spec: VolumeSpec
    var path: String?       // 已挂载路径
    var healthy: Bool
    var note: String
    var pausedUntil: TimeInterval
    var mounted: Bool { path != nil }
}

extension Config {
    private enum Key: String, CodingKey {
        case server, account, volumes, intervalSeconds, healthSeconds
        case autoSubscribeNew, autoConnectPrinters, autoRepairDeadMounts, pausedUntil
    }

    /// 显式解码：任何键缺失都退回默认值，避免"加了字段→旧配置整体读不出来"这类静默失效
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        func d<T: Decodable>(_ k: Key, _ fallback: T) -> T {
            (try? c.decodeIfPresent(T.self, forKey: k)) ?? nil ?? fallback
        }
        server = d(.server, "")
        account = d(.account, "")
        volumes = d(.volumes, [VolumeSpec]())
        intervalSeconds = d(.intervalSeconds, 30)
        healthSeconds = d(.healthSeconds, 180)
        autoSubscribeNew = d(.autoSubscribeNew, false)
        autoConnectPrinters = d(.autoConnectPrinters, false)
        autoRepairDeadMounts = d(.autoRepairDeadMounts, false)
        pausedUntil = d(.pausedUntil, [String: Double]())
    }
}

extension VolumeSpec {
    private enum Key: String, CodingKey { case share, hidden, enabled }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        share = (try? c.decode(String.self, forKey: .share)) ?? ""
        hidden = (try? c.decodeIfPresent(Bool.self, forKey: .hidden)) ?? nil ?? false
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? nil ?? true
    }
}
