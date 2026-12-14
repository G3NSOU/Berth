import AppKit

let argv = CommandLine.arguments

func emit(_ s: String) { FileHandle.standardOutput.write(Data((s + "\n").utf8)) }

if argv.contains("--version") {
    emit("Berth \(AppInfo.version) (\(AppInfo.build))")
    exit(0)
}

if argv.contains("--once") || argv.contains("--status") || argv.contains("--json") {
    if argv.contains("--once") || argv.contains("--json") || argv.contains("--status") {
        Engine.shared.runOnce(dryRun: !argv.contains("--mount"))
    }
    let st = Engine.shared.states
    if argv.contains("--json") {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        struct Out: Encodable {
            let server: String
            let account: String
            let volumes: [V]
            struct V: Encodable {
                let share: String
                let mounted: Bool
                let hidden: Bool
                let path: String?
                let note: String
            }
        }
        let c = ConfigStore.shared.config
        let o = Out(server: c.server, account: c.account,
                    volumes: st.map { Out.V(share: $0.spec.share, mounted: $0.mounted,
                                           hidden: $0.spec.hidden, path: $0.path, note: $0.note) })
        emit(String(data: (try? enc.encode(o)) ?? Data(), encoding: .utf8) ?? "{}")
    } else {
        emit("server  = \(ConfigStore.shared.config.server)  account = \(ConfigStore.shared.config.account)"
             + "   （只读检查；要真挂载：--once --mount）")
        if st.isEmpty { emit("(还没勾选要常驻的共享：菜单栏图标 →「添加/管理共享…」)") }
        for s in st {
            let mark = s.mounted ? "✓" : "✗"
            let tag = s.spec.hidden ? " [静默]" : ""
            emit("\(mark) \(s.spec.share)\(tag)  \(s.path ?? s.note)")
        }
    }
    exit(0)
}

// MARK: 部署开关（给同事批量装机用，密码不进配置文件）
if let i = argv.firstIndex(of: "--import-config"), i + 1 < argv.count {
    let src = URL(fileURLWithPath: (argv[i + 1] as NSString).expandingTildeInPath)
    guard let d = try? Data(contentsOf: src),
          let c = try? JSONDecoder().decode(Config.self, from: d) else {
        emit("配置文件读不了：\(src.path)"); exit(2)
    }
    ConfigStore.shared.update { cur in
        cur.server = c.server; cur.account = c.account; cur.volumes = c.volumes
        cur.intervalSeconds = c.intervalSeconds; cur.healthSeconds = c.healthSeconds
        cur.autoSubscribeNew = c.autoSubscribeNew
        cur.autoConnectPrinters = c.autoConnectPrinters
        cur.autoRepairDeadMounts = c.autoRepairDeadMounts
    }
    emit("已导入 \(c.volumes.count) 个卷的配置（\(c.account)@\(c.server)），还需要在设置里填一次密码")
    exit(0)
}
if argv.contains("--enable-login-item") { Engine.shared.setLaunchAtLogin(true); exit(0) }
if argv.contains("--disable-login-item") { Engine.shared.setLaunchAtLogin(false); exit(0) }
if argv.contains("--login-item") {
    emit(Engine.shared.launchesAtLogin ? "登录自启：已开" : "登录自启：未开")
    exit(0)
}

if argv.contains("--probe") {
    Engine.shared.runOnce(dryRun: true)
    for st in Engine.shared.states {
        guard let pth = st.path else { emit("\(st.spec.share)\t未挂载"); continue }
        let t0 = Date()
        let r = Mounts.probe(path: pth, timeout: 4)
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        emit("\(st.spec.share)\t\(r)\t\(ms)ms\t\(pth)")
    }
    exit(0)
}

if argv.contains("--adopt") {
    let added = Engine.shared.adoptCurrentMounts()
    emit(added.isEmpty ? "没有需要收编的挂载（配置已覆盖实际状态）"
                       : "已收编 \(added.count) 个：\(added.joined(separator: ", "))")
    exit(0)
}
if argv.contains("--verify") {
    let v = Engine.shared.verify()
    for s in v.missing { emit("缺失  \(s)") }
    for s in v.extra { emit("未纳管 \(s)") }
    if v.missing.isEmpty { emit("✓ 配置里的卷都实际挂着") }
    exit(v.missing.isEmpty ? 0 : 1)
}

if argv.contains("--printers") {
    switch NasPrinters.fetch(server: ConfigStore.shared.config.server) {
    case .failure(let f): emit("打印队列： " + f.message)
    case .success(let qs):
        for q in qs { emit("\(q.name)\t\(q.state)\t\(q.device)\t\(q.ipp)") }
        if qs.isEmpty { emit("(NAS 上没有队列)") }
    }
    exit(0)
}

if argv.contains("--local-queues") {
    emit("本机默认 = \(NasPrinters.localDefault().isEmpty ? "未设置" : NasPrinters.localDefault())")
    for n in NasPrinters.localNames() { emit("  \(n)") }
    exit(0)
}

if let i = argv.firstIndex(of: "--connect-printer"), i + 1 < argv.count {
    let nm = argv[i + 1]
    let bound = NasPrinters.alreadyBound(nm)
    let err = NasPrinters.connect(name: nm, server: ConfigStore.shared.config.server)
    if !err.isEmpty { emit("失败：\(err)"); exit(1) }
    emit(bound ? "本机已有队列 \(nm)，未重复创建" : "已连接 \(nm)")
    exit(0)
}

if let i = argv.firstIndex(of: "--auto"), i + 2 < argv.count {
    let on = argv[i + 2] == "on" || argv[i + 2] == "true" || argv[i + 2] == "1"
    switch argv[i + 1] {
    case "new", "shares": Engine.shared.setOption(\.autoSubscribeNew, on)
    case "printers": Engine.shared.setOption(\.autoConnectPrinters, on)
    case "repair": Engine.shared.setOption(\.autoRepairDeadMounts, on)
    default: emit("未知开关：\(argv[i + 1])（可用 new / printers / repair）"); exit(2)
    }
    emit("\(argv[i + 1]) = \(on ? "on" : "off")")
    exit(0)
}

if let i = argv.firstIndex(of: "--forget"), i + 1 < argv.count {
    let nm = argv[i + 1]
    let unmount = argv.contains("--and-unmount")
    emit(Engine.shared.forget(share: nm, unmount: unmount)
         ? "已从列表移除：\(nm)" + (unmount ? "（并弹出）" : "")
         : "列表里没有「\(nm)」")
    exit(0)
}

if argv.contains("--new-shares") {
    Engine.shared.runExtensionPassNow()
    let list = Engine.shared.pendingNewShares
    if list.isEmpty { emit("没有未纳管的共享（以 \(ConfigStore.shared.config.account) 身份能看到的都已在你列表里）") }
    for s in list { emit("未纳管  \(s)") }
    exit(0)
}

if argv.contains("--extend") {
    let before = ConfigStore.shared.config.volumes.count
    Engine.shared.runExtensionPassNow()
    let after = ConfigStore.shared.config.volumes.count
    emit("扫描完成：卷 \(before) -> \(after)；日志见 \(ConfigStore.shared.root.path)/berth.log")
    exit(0)
}

if let i = argv.firstIndex(of: "--set-server"), i + 1 < argv.count {
    let old = ConfigStore.shared.config.server
    let services = (try? BonjourScan.scan().get()) ?? []
    switch SMBAddress.canonical(argv[i + 1], among: services) {
    case .failure(let error): emit(error.message); exit(2)
    case .success(let server):
        guard Engine.shared.save(server: server, account: ConfigStore.shared.config.account) else {
            emit("无法保存服务器地址"); exit(1)
        }
        emit("服务器：\(old.isEmpty ? "未配置" : old) → \(server)")
    }
    exit(0)
}

if argv.contains("--options") {
    let c = ConfigStore.shared.config
    emit("自动收入新共享     = \(c.autoSubscribeNew ? "on" : "off")")
    emit("自动连接飞牛打印机 = \(c.autoConnectPrinters ? "on" : "off")")
    emit("卡死卷自动修复     = \(c.autoRepairDeadMounts ? "on" : "off")")
    emit("对齐间隔 \(c.intervalSeconds)s / 巡检间隔 \(c.healthSeconds)s")
    exit(0)
}

if argv.contains("--selftest") {
    _ = NSApplication.shared
    let c = AppController()
    let cfg = ConfigStore.shared.config
    emit("berth \(AppInfo.version) selftest  (macOS \(ProcessInfo.processInfo.operatingSystemVersionString))")
    emit("  " + c.selfTest())
    emit("  keychain  = " + (Engine.shared.hasCredentials() ? "已有 \(cfg.account)@\(cfg.server) 的凭据" : "缺凭据，请在设置里填一次密码"))
    switch Discoverer.shares(server: cfg.server, account: cfg.account) {
    case .success(let sh): emit("  shares    = 以 \(cfg.account) 身份可见 \(sh.count) 个")
    case .failure(let f): emit("  shares    = " + f.message)
    }
    exit(0)
}

if argv.contains("--discover-servers") {
    switch BonjourScan.scan() {
    case .failure(let error): emit(error.message); exit(1)
    case .success(let servers):
        for server in servers { emit("\(server.name)\t\(server.address)\t\(server.host)") }
        if servers.isEmpty { emit("未发现局域网 SMB 服务") }
    }
    exit(0)
}

// 敲错参数时不要顺手把 GUI 拉起来（菜单栏 App 会多出一个图标）
let known: Set<String> = ["--version", "--once", "--mount", "--status", "--json", "--probe", "--printers",
                          "--local-queues", "--new-shares", "--extend", "--adopt", "--verify", "--selftest",
                          "--options", "--import-config", "--connect-printer", "--auto", "--dump-menu", "--dump-ui", "--first-run-check", "--set-server", "--forget",
                          "--enable-login-item", "--disable-login-item", "--login-item", "--discover-servers", "--help", "-h"]
if let bad = argv.dropFirst().first(where: { $0.hasPrefix("--") && !known.contains($0) }) {
    emit("未知参数：\(bad)")
    emit("可用：--version --once [--mount] --status --json --probe --printers --local-queues --new-shares "
         + "--extend --adopt --verify --selftest --options --import-config <路径> --connect-printer <队列名> "
         + "--auto <new|printers|repair> <on|off> --enable-login-item --disable-login-item --login-item")
    exit(2)
}
if argv.contains("--help") || argv.contains("-h") {
    emit("Berth \(AppInfo.version) — 菜单栏常驻，保持飞牛 SMB 共享连着")
    emit("GUI：打开设置，选择发现的 NAS 或填地址，用自己的账号核对并勾选共享")
    emit("发现局域网 SMB：--discover-servers")
    emit("CLI：--once 看差异（加 --mount 才真挂），--verify 对账，--adopt 收编现有挂载，")
    emit("     --new-shares 列 NAS 上未纳管的共享，--printers/--local-queues 看队列，")
    emit("     --auto new|printers|repair on|off 切开关，--selftest 部署自检，--import-config 导别人的卷列表")
    emit("     --first-run-check 看它会不会弹设置窗，--dump-menu/--dump-ui 把界面文案打出来")
    emit("密码只在当前用户的登录钥匙串里，不进配置文件")
    exit(0)
}

// 构造一次设置窗口（不显示），把控件文案打出来自查排版
if argv.contains("--dump-ui") {
    _ = NSApplication.shared
    let w = SettingsWindow()
    w.layoutForCheck()
    exit(0)
}

if argv.contains("--first-run-check") {
    emit(AppController.needsSetup(ConfigStore.shared.config)
         ? "首次运行：打开 App 会自动弹设置窗口"
         : "已配置：只在菜单栏放图标，不弹任何窗口（\(ConfigStore.shared.config.account)@\(ConfigStore.shared.config.server)）")
    exit(0)
}

// 把真实菜单结构打出来（改文案后自查用，不会真的显示菜单）
if argv.contains("--dump-menu") {
    _ = NSApplication.shared
    let c = AppController()
    Engine.shared.runOnce(dryRun: true)
    var n = 0
    func walk(_ m: NSMenu, _ depth: Int) {
        for it in m.items {
            n += 1
            if it.isSeparatorItem { emit(String(repeating: "  ", count: depth) + "──") ; continue }
            let tip = it.toolTip.map { "  ⟵ " + $0 } ?? ""
            let mark = it.state == .on ? "[✓] " : (it.isEnabled ? "    " : "[禁] ")
            emit(String(repeating: "  ", count: depth) + mark + it.title + tip)
            if let s = it.submenu { walk(s, depth + 1) }
        }
    }
    walk(c.dumpMenu(), 0)
    emit("── 共 \(n) 项")
    exit(0)
}

// 已经有一个在跑 → 让它把设置窗弹出来，自己退出。菜单栏图标被刘海挡住时的自救路径
let bundleID = Bundle.main.bundleIdentifier ?? "com.g3nsou.berth"
let me = ProcessInfo.processInfo.processIdentifier
if NSWorkspace.shared.runningApplications.contains(where: {
    $0.bundleIdentifier == bundleID && $0.processIdentifier != me
}) {
    DistributedNotificationCenter.default().postNotificationName(
        Notification.Name(bundleID + ".show"), object: nil, userInfo: nil, deliverImmediately: false)
    emit("Berth 已经在运行了（菜单栏上的硬盘图标）。已让它弹出设置窗口。")
    emit("想看当前状态：\(Bundle.main.executablePath ?? "Berth") --status")
    CFRunLoopRunInMode(.defaultMode, 0.4, false)   // 给通知一点投递时间，别立刻退
    exit(0)
}

let app = NSApplication.shared
let controller = AppController()
app.delegate = controller
app.setActivationPolicy(.accessory)
app.run()
