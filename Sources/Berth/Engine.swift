import AppKit
import Foundation
import Network
import ServiceManagement

/// 单一后台队列 + 事件驱动，无常驻线程；空闲时只有一个 Timer 与一个 NWPathMonitor
final class Engine {
    static let shared = Engine()

    private let q = DispatchQueue(label: "berth.engine", qos: .utility)
    private var timer: Timer?
    private var monitor: NWPathMonitor?
    private var _states: [VolumeState] = []
    private let stateLock = NSLock()
    private var wakeObserver: NSObjectProtocol?
    private var scheduled: DispatchWorkItem?
    private var addressCache: (server: String, until: Date, scope: SMBMountScope)?
    private var lastListAttempt = Date.distantPast
    private var activeIdentity = ""
    private var lastHealthCheck = Date.distantPast
    private var strikes: [String: Int] = [:]

    private init() {}

    var states: [VolumeState] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _states
    }

    private func publish(_ states: [VolumeState]) {
        stateLock.lock()
        _states = states
        stateLock.unlock()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.statesChanged, object: nil)
        }
    }

    static let statesChanged = Notification.Name("BerthStatesChanged")

    // MARK: 生命周期

    func start() {
        q.async { [weak self] in self?.scheduleReconnect(reason: "启动") }
        let iv = max(15.0, Double(ConfigStore.shared.config.intervalSeconds))
        let t = Timer(timeInterval: iv, repeats: true) { [weak self] _ in
            self?.q.async { [weak self] in self?.reconcile(reason: "定时") }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t

        let m = NWPathMonitor()
        m.pathUpdateHandler = { [weak self] path in
            guard let self = self else { return }
            if path.status == .satisfied { self.scheduleReconnect(reason: "网络就绪") }
        }
        m.start(queue: q)
        monitor = m

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: nil
        ) { [weak self] _ in
            self?.q.async { [weak self] in self?.scheduleReconnect(reason: "唤醒") }
        }
    }

    private func scheduleReconnect(reason: String) {
        scheduled?.cancel()
        addressCache = nil
        lastListAttempt = .distantPast
        lastAttempt.removeAll()
        let next = DispatchWorkItem { [weak self] in
            self?.scheduled = nil
            self?.reconcile(reason: reason)
        }
        scheduled = next
        q.asyncAfter(deadline: .now() + 4, execute: next)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        monitor?.cancel()
        monitor = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
    }

    // MARK: 核心：把"想要的状态"对齐到"实际状态"

    private var lastAttempt: [String: Date] = [:]
    private var lastShares = Date.distantPast
    private var lastPrinters = Date.distantPast
    /// 扩展动作（列新共享 / 建打印队列）各自最多 10 分钟一次，避免常驻开销
    static let extendSeconds: TimeInterval = 600

    private func identity(_ cfg: Config) -> String { "\(cfg.account)@\(cfg.server)" }

    func mountScope(for cfg: Config, in table: [MountEntry], servers: [SMBServer]? = nil) -> SMBMountScope {
        let direct = SMBMountScope(server: cfg.server, account: cfg.account)
        guard !cfg.server.isEmpty, !cfg.account.isEmpty,
              table.contains(where: { $0.fstype == "smbfs" && direct.share(in: $0) == nil }) else { return direct }
        let services = servers ?? ((try? BonjourScan.scan().get()) ?? [])
        let matches = services.filter { $0.matches(cfg.server) }
        guard matches.count == 1, let match = matches.first else { return direct }
        // An alias advertised by another SMB service is ambiguous.
        let ambiguous = Set(services.filter { $0.address != match.address }.flatMap(\.aliases))
        return SMBMountScope(server: cfg.server, account: cfg.account, aliases: match.aliases.subtracting(ambiguous))
    }

    func reconcile(reason: String, dryRun: Bool = false) {
        if !dryRun, scheduled != nil { return }
        let store = ConfigStore.shared
        let cfg = store.config
        guard !cfg.server.isEmpty, !cfg.account.isEmpty else {
            publish([])
            return
        }

        let id = identity(cfg)
        if activeIdentity != id {
            activeIdentity = id
            lastListAttempt = .distantPast
            lastShares = .distantPast
            lastPrinters = .distantPast
            lastAttempt.removeAll()
            setFresh([])
        }
        let table = Mounts.table()
        let scope: SMBMountScope
        if let cache = addressCache, cache.server == id, cache.until > Date() {
            scope = cache.scope
        } else {
            scope = mountScope(for: cfg, in: table)
            addressCache = (id, Date().addingTimeInterval(45), scope)
        }
        let now = Date().timeIntervalSince1970
        let previous = Dictionary(states.map { ($0.spec.share, $0) }, uniquingKeysWith: { first, _ in first })
        let volumes = cfg.volumes.filter(\.enabled)
        let missing = volumes.contains {
            (cfg.pausedUntil[$0.share] ?? 0) <= now && scope.path(forShare: $0.share, in: table) == nil
        }
        var available: [String: String]?
        var listFailure = "等待重新核对 NAS 共享列表"
        if !dryRun, missing, Date().timeIntervalSince(lastListAttempt) >= 15 {
            lastListAttempt = Date()
            switch Discoverer.shares(server: cfg.server, account: cfg.account) {
            case .success(let all):
                recordShares(all, cfg: cfg)
                available = Dictionary(all.map { ($0.name.lowercased(), $0.name) }, uniquingKeysWith: { first, _ in first })
            case .failure(let failure):
                listFailure = failure.message
            }
        }
        var list: [VolumeState] = []
        for volume in volumes {
            let path = scope.path(forShare: volume.share, in: table)
            let until = cfg.pausedUntil[volume.share] ?? 0
            var state = VolumeState(spec: volume, path: path, healthy: true, note: "", pausedUntil: 0)
            if until > now {
                state.note = "已暂停自动重连"
                state.pausedUntil = until
            } else if let path {
                if previous[volume.share]?.path == path, previous[volume.share]?.healthy == false {
                    state.healthy = false
                    state.note = previous[volume.share]?.note ?? ""
                }
            } else if dryRun {
                state.note = "只读检查，未发起挂载"
            } else if let available {
                if let actualName = available[volume.share.lowercased()] {
                    if let tried = lastAttempt[volume.share], Date().timeIntervalSince(tried) < 60 {
                        state.note = previous[volume.share]?.note ?? "等待重试"
                        state.healthy = false
                    } else {
                        let current = store.config
                        guard identity(current) == id else { return }
                        guard current.volumes.contains(volume), (current.pausedUntil[volume.share] ?? 0) <= now else { continue }
                        lastAttempt[volume.share] = Date()
                        var actual = volume
                        actual.share = actualName
                        let error = Mounts.mount(server: cfg.server, account: cfg.account, spec: actual,
                                                 target: store.mountPoint(for: actual), scope: scope)
                        state.path = scope.path(forShare: actualName, in: Mounts.table())
                        if let path = state.path {
                            lastAttempt.removeValue(forKey: volume.share)
                            Log.write("挂载成功 [\(reason)] \(volume.share) -> \(path)")
                        } else {
                            state.note = error.isEmpty ? "系统尚未报告挂载路径，稍后重试" : error
                            state.healthy = false
                            Log.write("挂载失败 [\(reason)] \(volume.share): \(state.note)")
                        }
                    }
                } else {
                    lastAttempt.removeValue(forKey: volume.share)
                    state.note = "共享已消失或当前账号已不可见，同名共享恢复后会自动连接"
                }
            } else {
                state.note = listFailure == "等待重新核对 NAS 共享列表"
                    ? (previous[volume.share]?.note ?? listFailure) : listFailure
                state.healthy = false
            }
            list.append(state)
        }

        publish(list)
        guard !dryRun else { return }
        if Date().timeIntervalSince(lastHealthCheck) > Double(cfg.healthSeconds) {
            lastHealthCheck = Date()
            if reason == "唤醒" || reason == "网络就绪" { strikes.removeAll() }
            q.async { [weak self] in self?.healthPass(list, cfg: cfg, scope: scope) }
        }
        if list.contains(where: { $0.mounted }) {
            q.async { [weak self] in self?.extensionPass() }
        }
    }

    private func recordShares(_ all: [ShareInfo], cfg: Config) {
        lastShares = Date()
        let known = Set(cfg.volumes.map { $0.share.lowercased() })
        let fresh = all.filter { !known.contains($0.name.lowercased()) }
        setFresh(cfg.autoSubscribeNew ? [] : fresh.map(\.name))
        guard cfg.autoSubscribeNew, !fresh.isEmpty else { return }
        ConfigStore.shared.update { current in
            guard identity(current) == identity(cfg), current.autoSubscribeNew else { return }
            let existing = Set(current.volumes.map { $0.share.lowercased() })
            current.volumes += fresh.filter { !existing.contains($0.name.lowercased()) }.map { VolumeSpec(share: $0.name) }
        }
    }

    /// 新卷 / 飞牛打印机：把"配置里没有但 NAS 上已经有"的东西收进来
    private func extensionPass() {
        let cfg = ConfigStore.shared.config
        if Date().timeIntervalSince(lastShares) > Self.extendSeconds {
            lastShares = Date()
            switch Discoverer.shares(server: cfg.server, account: cfg.account) {
            case .success(let all):
                recordShares(all, cfg: cfg)
            case .failure(let f):
                Log.write("扫描新共享失败：\(f.message)")
            }
        }
        if cfg.autoConnectPrinters, Date().timeIntervalSince(lastPrinters) > Self.extendSeconds {
            lastPrinters = Date()
            switch NasPrinters.fetch(server: cfg.server) {
            case .success(let qs):
                for qq in qs where NasPrinters.safeName(qq.name) == qq.name {
                    let err = NasPrinters.connect(name: qq.name, server: cfg.server)
                    if !err.isEmpty { Log.write("连接打印机 \(qq.name) 失败：\(err)") }
                }
            case .failure(let f):
                Log.write("扫描飞牛打印机失败：\(f.message)")
            }
        }
    }

    /// 可见但未纳管的共享：默认只提醒、不擅自挂载（一台 NAS 上往往有你不想挂的盘）
    /// 用轻量锁而不是 q.sync，免得菜单在主线程等一次正在进行的挂载
    private let freshLock = NSLock()
    private var freshShares: [String] = []
    private func setFresh(_ list: [String]) {
        freshLock.lock(); freshShares = list; freshLock.unlock()
    }
    var pendingNewShares: [String] {
        freshLock.lock(); defer { freshLock.unlock() }; return freshShares
    }

    func noteAdded(share: String) {
        freshLock.lock()
        freshShares.removeAll { $0 == share }
        freshLock.unlock()
    }

    /// 立刻跑一次扩展扫描（CLI / 刚打开开关时用）
    func runExtensionPassNow() {
        q.sync { [weak self] in
            self?.lastShares = .distantPast
            self?.lastPrinters = .distantPast
            self?.extensionPass()
        }
    }

    /// 菜单 / CLI 共用的开关
    func setOption(_ keyPath: WritableKeyPath<Config, Bool>, _ on: Bool) {
        ConfigStore.shared.update { c in c[keyPath: keyPath] = on }
        Log.write("开关 \(label(for: keyPath))：\(on ? "开" : "关")")
        if on {
            q.async { [weak self] in
                self?.lastShares = .distantPast
                self?.lastPrinters = .distantPast
                self?.extensionPass()
            }
        }
    }

    private func label(for keyPath: WritableKeyPath<Config, Bool>) -> String {
        switch keyPath {
        case \Config.autoSubscribeNew: return "自动收入新共享"
        case \Config.autoConnectPrinters: return "自动连接飞牛打印机"
        case \Config.autoRepairDeadMounts: return "卡死卷自动修复"
        default: return "选项"
        }
    }

    /// 假挂载检测：默认只报警并在菜单里标出来，不擅自卸载你正在用的卷
    private func healthPass(_ snapshot: [VolumeState], cfg: Config, scope: SMBMountScope) {
        var checked = snapshot
        let table = Mounts.table()
        for index in checked.indices {
            guard let path = checked[index].path,
                  scope.path(forShare: checked[index].spec.share, in: table) == path,
                  checked[index].pausedUntil == 0 else { continue }
            switch Mounts.probe(path: path, timeout: 4) {
            case .ok:
                strikes.removeValue(forKey: path)
                checked[index].healthy = true
                checked[index].note = ""
            case .missing:
                strikes.removeValue(forKey: path)
                checked[index].healthy = false
                checked[index].note = "挂载路径暂时无法访问"
            case .blocked:
                let count = (strikes[path] ?? 0) + 1
                strikes[path] = count
                checked[index].healthy = false
                checked[index].note = "卷仍在挂载表中，但访问超时"
                let current = ConfigStore.shared.config
                if current.autoRepairDeadMounts, identity(current) == identity(cfg), count >= 3,
                   current.volumes.contains(checked[index].spec),
                   scope.path(forShare: checked[index].spec.share, in: Mounts.table()) == path {
                    let error = Mounts.unmount(path: path)
                    if error.isEmpty {
                        strikes.removeValue(forKey: path)
                        checked[index].path = nil
                        checked[index].note = "卷已弹出，等待重连"
                    } else {
                        checked[index].note = "卷访问超时且无法安全弹出"
                    }
                }
            }
        }
        publish(checked)
    }

    // MARK: 以实际挂载表为准

    @discardableResult
    func adoptCurrentMounts() -> [String] {
        let cfg = ConfigStore.shared.config
        guard !cfg.account.isEmpty, !cfg.server.isEmpty else { return [] }
        let table = Mounts.table()
        let scope = mountScope(for: cfg, in: table)
        var added: [String] = []
        ConfigStore.shared.update { current in
            guard identity(current) == identity(cfg) else { return }
            for entry in table {
                guard let share = scope.share(in: entry), !share.isEmpty,
                      !current.volumes.contains(where: { $0.share.caseInsensitiveCompare(share) == .orderedSame }) else { continue }
                current.volumes.append(VolumeSpec(share: share, hidden: !entry.to.hasPrefix("/Volumes/")))
                added.append(share)
            }
        }
        return added
    }

    func verify() -> (missing: [String], extra: [String]) {
        let table = Mounts.table()
        let cfg = ConfigStore.shared.config
        let scope = mountScope(for: cfg, in: table)
        let missing = cfg.volumes.filter { $0.enabled && scope.path(forShare: $0.share, in: table) == nil }.map(\.share)
        let managed = Set(cfg.volumes.map { $0.share.lowercased() })
        let extra = table.compactMap { entry -> String? in
            guard let share = scope.share(in: entry), !managed.contains(share.lowercased()) else { return nil }
            return "\(share) @ \(entry.to)"
        }
        return (missing, extra)
    }

    private func currentPath(for share: String) -> String? {
        let cfg = ConfigStore.shared.config
        let table = Mounts.table()
        return mountScope(for: cfg, in: table).path(forShare: share, in: table)
    }

    // MARK: 供 UI 调用

    func connect(share: String, hidden: Bool) {
        noteAdded(share: share)
        store { c in
            if !c.volumes.contains(where: { $0.share == share }) {
                c.volumes.append(VolumeSpec(share: share, hidden: hidden, enabled: true))
            } else if let i = c.volumes.firstIndex(where: { $0.share == share }) {
                c.volumes[i].enabled = true
                c.volumes[i].hidden = hidden
                c.pausedUntil.removeValue(forKey: share)
            }
        }
        reconcileNow()
    }

    /// 断开并暂停自动重连（默认 8 小时），避免用户点弹出后 App 又挂回来
    func disconnect(share: String, pauseHours: Double = 8) {
        guard let path = currentPath(for: share) else { return }
        let err = Mounts.unmount(path: path)
        if err.isEmpty {
            Log.write("已弹出：\(share)（\(pauseHours) 小时内不自动重连）")
        } else {
            Log.write("弹出失败：\(share) \(err)")
        }
        store { c in
            c.pausedUntil[share] = Date().timeIntervalSince1970 + pauseHours * 3600
        }
    }

    func resume(share: String) {
        store { c in c.pausedUntil.removeValue(forKey: share) }
        reconcileNow()
    }

    func setEnabled(share: String, _ on: Bool) {
        store { c in
            if let i = c.volumes.firstIndex(where: { $0.share == share }) {
                c.volumes[i].enabled = on
            }
            if on { c.pausedUntil.removeValue(forKey: share) }
        }
        q.async { [weak self] in self?.reconcile(reason: on ? "启用" : "停用") }
    }

    func setHidden(share: String, _ hidden: Bool) {
        store { c in
            if let i = c.volumes.firstIndex(where: { $0.share == share }) { c.volumes[i].hidden = hidden }
        }
    }

    /// 只从列表里去掉记录，不动挂载（共享被改名/删除时用这条）
    func forget(share: String, unmount: Bool = false) -> Bool {
        if unmount, let path = currentPath(for: share) {
            _ = Mounts.unmount(path: path)
        }
        var hit = false
        store { c in
            let before = c.volumes.count
            c.volumes.removeAll { $0.share == share }
            c.pausedUntil.removeValue(forKey: share)
            hit = c.volumes.count != before
        }
        if hit {
            Log.write("已从列表移除：\(share)")
            reconcileNow()
        }
        return hit
    }

    @discardableResult
    func save(server: String, account: String, selections: [VolumeSpec]? = nil, keepExisting: Bool = true) -> Bool {
        let saved = ConfigStore.shared.update { c in
            if !keepExisting {
                c.volumes = []
                c.pausedUntil = [:]
            }
            c.server = server
            c.account = account
            for spec in selections ?? [] {
                if let index = c.volumes.firstIndex(where: { $0.share.caseInsensitiveCompare(spec.share) == .orderedSame }) {
                    c.volumes[index] = spec
                } else if spec.enabled {
                    c.volumes.append(spec)
                }
            }
        }
        if saved { reconcileNow() }
        return saved
    }

    func hasCredentials() -> Bool {
        let c = ConfigStore.shared.config
        guard !c.server.isEmpty, !c.account.isEmpty else { return false }
        return Keychain.has(server: c.server, account: c.account)
    }

    /// CLI / 首次启动用：在当前调用栈里同步对齐一次
    func runOnce(dryRun: Bool = false) { q.sync { [weak self] in self?.reconcile(reason: "一次性", dryRun: dryRun) } }

    func reconcileNow() {
        q.async { [weak self] in
            guard let self else { return }
            self.lastAttempt.removeAll()
            self.lastListAttempt = .distantPast
            self.addressCache = nil
            self.reconcile(reason: "手动")
        }
    }

    func statusLines() -> [String] {
        states.map { st in
            let mark = st.mounted ? (st.note.isEmpty ? "ok" : st.note) : "down"
            return "\(st.spec.share)\t\(mark)\t\(st.path ?? "-")"
        }
    }

    // MARK: 登录项（macOS 13+ 的官方 API，不需要 root）

    var launchesAtLogin: Bool {
        if #available(macOS 13, *) { return SMAppService.mainApp.status == .enabled }
        return false
    }

    func setLaunchAtLogin(_ on: Bool) {
        guard #available(macOS 13, *) else { Log.write("该系统不支持 SMAppService"); return }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            Log.write("登录自启：\(on ? "开" : "关")")
        } catch {
            Log.write("登录自启设置失败：\(error.localizedDescription)")
        }
    }

    private func store(_ block: (inout Config) -> Void) {
        ConfigStore.shared.update(block)
    }
}
