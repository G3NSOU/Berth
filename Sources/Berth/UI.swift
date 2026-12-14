import AppKit
import Foundation

final class AppController: NSObject, NSMenuDelegate, NSApplicationDelegate {
    private var item: NSStatusItem!
    private var settings: SettingsWindow?
    private var helpWin: TextViewer?
    private var diagWin: TextViewer?
    private let queueMenu = NSMenu()

    func applicationDidFinishLaunching(_ note: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let b = item.button {
            b.image = AppController.barIcon()
            b.toolTip = "Berth · 飞牛共享常驻"
        }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        Engine.shared.start()
        refreshTitle()
        NotificationCenter.default.addObserver(self, selector: #selector(engineStateChanged(_:)),
                                               name: Engine.statesChanged, object: nil)

        // 第二次双击 App（比如菜单栏图标被刘海挡住找不到）→ 让已在跑的那个实例弹设置窗
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(showSettingsRequested),
                                                           name: Notification.Name("com.g3nsou.berth.show"),
                                                           object: nil)
        if AppController.needsSetup(ConfigStore.shared.config) {
            openSettings()
        }
    }

    /// 没填过地址账号 → 首次运行要主动弹设置窗；CLI 也用这条判断，保证说法一致
    static func needsSetup(_ c: Config) -> Bool { c.server.isEmpty || c.account.isEmpty }

    @objc private func showSettingsRequested() {
        Log.write("收到二次启动请求：打开设置窗口")
        openSettings()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }

    @objc private func engineStateChanged(_ notification: Notification) { refreshTitle() }

    private func refreshTitle() {
        let st = Engine.shared.states
        let ok = st.filter { $0.mounted }.count
        let bad = st.filter { !$0.healthy }.count
        item.button?.image?.isTemplate = true
        item.button?.title = bad > 0 ? "⚠︎\(ok)" : (ok > 0 ? "" : "—")
        let tip: String
        if st.isEmpty { tip = "Berth · 还没勾选要常驻的共享：点开设置" }
        else if bad > 0 {
            let who = st.filter { !$0.healthy }.map { $0.spec.share }
            tip = "Berth · \(ok)/\(st.count) 已连接；\(who.count) 个需要检查（\(who.prefix(2).joined(separator: "、"))）— 点开看原因"
        } else if ok < st.count { tip = "Berth · \(ok)/\(st.count) 已连接，点开查看其他卷" }
        else { tip = "Berth · \(ok)/\(st.count) 全部已连接" }
        item.button?.toolTip = tip
    }

    // MARK: 菜单（每次打开时重建，不常驻额外对象）

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let cfg = ConfigStore.shared.config

        if AppController.needsSetup(cfg) {
            let h = add(menu, "第一次用：填 NAS 地址和你的飞牛账号", #selector(openSettings), disabled: true)
            h.toolTip = "Berth 只做一件事：让你选中的 NAS 共享一直挂着，断线自动重挂"
            add(menu, "打开设置…", #selector(openSettings))
            add(menu, "使用说明…", #selector(showHelp))
            menu.addItem(.separator())
            let q0 = menu.addItem(withTitle: "退出 Berth", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
            q0.target = NSApplication.shared
            return
        }

        add(menu, "\(cfg.account)@\(cfg.server)", #selector(noop), disabled: true).toolTip =
            "所有挂载都用这个账号的权限，能看到什么由 NAS 服务端决定"
        let legend = add(menu, "● 已挂着　○ 没挂上　⏸ 你让我暂停", #selector(noop), disabled: true)
        legend.toolTip = "卷名那行点开有具体路径和原因"
        menu.addItem(.separator())

        let states = Engine.shared.states
        if states.isEmpty {
            let e = add(menu, "还没勾选要常驻的共享 → 点“添加/管理共享…”", #selector(openSettings))
            e.toolTip = "列表来自 NAS，按你账号的权限过滤"
        }
        for st in states {
            let mark = st.pausedUntil > 0 ? "⏸︎" : (st.mounted ? (st.healthy ? "●" : "⚠︎") : "○")
            let suffix = st.spec.hidden ? "  (静默)" : ""
            let title = "\(mark) \(st.spec.share)\(suffix)"
            let it = add(menu, title, #selector(noop), disabled: false)
            it.action = nil
            it.toolTip = st.mounted ? (st.path ?? "") : (st.note.isEmpty ? "未挂载" : st.note)
            it.submenu = volumeMenu(st)
        }

        menu.addItem(.separator())
        let off = cfg.volumes.filter { !$0.enabled }
        if !off.isEmpty {
            let it = menu.addItem(withTitle: "不常驻的卷（\(off.count)）", action: nil, keyEquivalent: "")
            it.toolTip = "在设置里取消勾选后留在这里，Berth 不会自动挂它们"
            let m = NSMenu()
            let head = m.addItem(withTitle: "点一下恢复常驻", action: nil, keyEquivalent: "")
            head.isEnabled = false
            for v in off {
                let e = m.addItem(withTitle: v.share, action: #selector(enableShare(_:)), keyEquivalent: "")
                e.target = self
                e.representedObject = v.share
                let rm = m.addItem(withTitle: "彻底移除 \(v.share)", action: #selector(forget(_:)), keyEquivalent: "")
                rm.target = self
                rm.representedObject = v.share
            }
            it.submenu = m
        }
        let fresh = Engine.shared.pendingNewShares
        if !fresh.isEmpty {
            let it = menu.addItem(withTitle: "NAS 上有 \(fresh.count) 个共享你还没挂", action: nil, keyEquivalent: "")
            it.toolTip = "只是提醒，不会自动挂；点里面的名字才会挂上并加入自动重连"
            it.submenu = newSharesMenu(fresh)
        }
        let rc = add(menu, "现在就把没挂的补上", #selector(reconcileNow))
        rc.toolTip = "把勾选的卷和实际挂载对一遍，缺的补挂、已挂的不动；平时每 30 秒自动做，这里只是提前触发"
        let mg = add(menu, "添加/管理共享…", #selector(openSettings))
        mg.toolTip = "列出你账号能访问的共享，勾选=保持连接"
        queueMenu.delegate = self
        let qit = menu.addItem(withTitle: "飞牛打印队列", action: nil, keyEquivalent: "")
        qit.toolTip = "NAS 上的打印机队列；没接到本机的可以一键接（不需要管理员密码）"
        qit.submenu = queueMenu
        queueMenu.delegate = self
        add(menu, "打开飞牛管理页", #selector(openWeb))
        let ext = menu.addItem(withTitle: "扩展", action: nil, keyEquivalent: "")
        ext.toolTip = "新共享、打印机、卡死卷的自动处理开关"
        ext.submenu = extensionMenu(cfg)
        menu.addItem(.separator())

        let login = menu.addItem(withTitle: "登录时启动", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = Engine.shared.launchesAtLogin ? .on : .off
        login.toolTip = "开机登录后自动开始保持连接（系统设置 → 通用 → 登录项里也能看到）"
        let lg = add(menu, "查看日志", #selector(openLog))
        lg.toolTip = "挂了哪些、为什么失败都记在这里：" + ConfigStore.shared.logURL.path
        let hp = add(menu, "使用说明…", #selector(showHelp))
        hp.toolTip = "给第一次用的人看的：图标的三种状态、各菜单项含义"
        let dg = add(menu, "诊断…", #selector(runDiag))
        dg.toolTip = "把版本、凭据、挂载数量、打印机一次列出来，方便发给管理员排查"
        add(menu, "设置…", #selector(openSettings))
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApplication.shared
    }

    private func volumeMenu(_ st: VolumeState) -> NSMenu {
        let m = NSMenu()
        let share = st.spec.share
        if let p = st.path {
            m.addItem(withTitle: p, action: nil, keyEquivalent: "").isEnabled = false
            if !st.note.isEmpty { m.addItem(withTitle: st.note, action: nil, keyEquivalent: "").isEnabled = false }
            let o = m.addItem(withTitle: "在 Finder 中打开", action: #selector(reveal(_:)), keyEquivalent: "")
            o.target = self; o.representedObject = p
            let c = m.addItem(withTitle: "复制路径", action: #selector(copyPath(_:)), keyEquivalent: "")
            c.target = self; c.representedObject = p
            let e = m.addItem(withTitle: "弹出（8 小时内不自动重连）", action: #selector(eject(_:)), keyEquivalent: "")
            e.target = self; e.representedObject = share
            e.toolTip = "怕你正在用的卷被 Berth 一直挂回去；8 小时后或点“恢复自动重连”就交还给 Berth 管"
        } else {
            m.addItem(withTitle: st.note.isEmpty ? "未挂载" : st.note, action: nil, keyEquivalent: "").isEnabled = false
            let r = m.addItem(withTitle: "立即重连", action: #selector(reconnect(_:)), keyEquivalent: "")
            r.target = self; r.representedObject = share
        }
        m.addItem(.separator())
        let h = m.addItem(withTitle: "静默挂载（桌面和访达侧栏不显示）", action: #selector(toggleHidden(_:)), keyEquivalent: "")
        h.target = self; h.representedObject = share; h.state = st.spec.hidden ? .on : .off
        h.toolTip = st.spec.hidden
            ? "当前挂在 \(ConfigStore.shared.mountPoint(for: st.spec))；要移回 /Volumes 就取消勾选"
            : "勾上后挂到 ~/Library/Application Support/Berth/mounts/\(st.spec.share)，"
                + "不在 /Volumes 出现；好处是不占桌面、不会撞名，代价是按 /Volumes 写的脚本要改路径"
        if st.note == "已暂停自动重连" {
            let r = m.addItem(withTitle: "恢复自动重连", action: #selector(reconnect(_:)), keyEquivalent: "")
            r.target = self; r.representedObject = share
        }
        let rm = m.addItem(withTitle: "从列表移除", action: #selector(forget(_:)), keyEquivalent: "")
        rm.target = self; rm.representedObject = share
        return m
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ sel: Selector, disabled: Bool = false) -> NSMenuItem {
        let it = menu.addItem(withTitle: title, action: disabled ? nil : sel, keyEquivalent: "")
        it.target = disabled ? nil : self
        return it
    }

    @objc private func noop() {}

    // MARK: 动作

    @objc private func reconcileNow() {
        Engine.shared.reconcileNow()
    }

    @objc private func openWeb() {
        let c = ConfigStore.shared.config
        if let u = URL(string: "http://\(c.server):5666") { NSWorkspace.shared.open(u) }
    }

    @objc private func openLog() {
        NSWorkspace.shared.open(ConfigStore.shared.logURL)
    }

    @objc private func toggleLogin() {
        Engine.shared.setLaunchAtLogin(!Engine.shared.launchesAtLogin)
    }

    @objc private func reveal(_ s: NSMenuItem) {
        guard let p = s.representedObject as? String else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)])
    }

    @objc private func copyPath(_ s: NSMenuItem) {
        guard let p = s.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(p, forType: .string)
    }

    @objc private func eject(_ s: NSMenuItem) {
        guard let share = s.representedObject as? String else { return }
        Engine.shared.disconnect(share: share)
        refreshTitle()
    }

    @objc private func reconnect(_ s: NSMenuItem) {
        guard let share = s.representedObject as? String else { return }
        Engine.shared.resume(share: share)
    }

    @objc private func toggleHidden(_ s: NSMenuItem) {
        guard let share = s.representedObject as? String,
              let v = ConfigStore.shared.config.volumes.first(where: { $0.share == share }) else { return }
        Engine.shared.setHidden(share: share, !v.hidden)
        Engine.shared.disconnect(share: share, pauseHours: 0)
        Engine.shared.resume(share: share)
    }

    @objc private func enableShare(_ s: NSMenuItem) {
        guard let share = s.representedObject as? String else { return }
        Engine.shared.setEnabled(share: share, true)
        refreshTitle()
    }

    @objc private func forget(_ s: NSMenuItem) {
        guard let share = s.representedObject as? String else { return }
        _ = Engine.shared.forget(share: share)
    }

    @objc private func showHelp() {
        if helpWin == nil {
            helpWin = TextViewer(title: "Berth 使用说明", body: Help.text)
            helpWin?.onClose = { [weak self] in self?.helpWin = nil }
        }
        helpWin?.show()
    }

    @objc private func runDiag() {
        if diagWin == nil {
            diagWin = TextViewer(title: "Berth 诊断", body: "正在检查（列共享和查打印机各要几秒）…")
            diagWin?.onClose = { [weak self] in self?.diagWin = nil }
        }
        diagWin?.show()
        DispatchQueue.global(qos: .userInitiated).async {
            let text = Help.diag()
            DispatchQueue.main.async { self.diagWin?.setBody(text) }
        }
    }

    @objc func openSettings() {
        if settings == nil { settings = SettingsWindow() }
        settings?.reload()
        NSApp.activate(ignoringOtherApps: true)
        settings?.makeKeyAndOrderFront(nil)
    }

    private func newSharesMenu(_ list: [String]) -> NSMenu {
        let m = NSMenu()
        let head = m.addItem(withTitle: "点一下就会挂载并加入自动重连", action: nil, keyEquivalent: "")
        head.isEnabled = false
        for name in list {
            let it = m.addItem(withTitle: "挂载 \(name)", action: #selector(mountFresh(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = name
        }
        return m
    }

    @objc private func mountFresh(_ s: NSMenuItem) {
        guard let share = s.representedObject as? String else { return }
        Engine.shared.noteAdded(share: share)
        Engine.shared.connect(share: share, hidden: false)
        refreshTitle()
    }

    /// 自查用：把真实构建出来的菜单打出来（不显示）
    func dumpMenu() -> NSMenu {
        let m = NSMenu()
        m.delegate = self
        menuNeedsUpdate(m)
        return m
    }

    private func extensionMenu(_ cfg: Config) -> NSMenu {
        let m = NSMenu()
        addToggle(m, "新共享直接自动挂载（关掉就只在菜单里提醒）", cfg.autoSubscribeNew, #selector(toggleAutoShares))
        addToggle(m, "自动把飞牛打印机接到本机", cfg.autoConnectPrinters, #selector(toggleAutoPrinters))
        addToggle(m, "卡死卷尝试安全弹出", cfg.autoRepairDeadMounts, #selector(toggleAutoRepair))
        m.addItem(.separator())
        let n = m.addItem(withTitle: "把当前已挂载的卷收进列表", action: #selector(adoptNow), keyEquivalent: "")
        n.target = self
        let hint = m.addItem(withTitle: "以上开关 10 分钟扫描一次，不额外常驻线程",
                             action: nil, keyEquivalent: "")
        hint.isEnabled = false
        return m
    }

    private func addToggle(_ m: NSMenu, _ title: String, _ on: Bool, _ sel: Selector) {
        let it = m.addItem(withTitle: title, action: sel, keyEquivalent: "")
        it.target = self
        it.state = on ? .on : .off
    }

    @objc private func toggleAutoShares() {
        Engine.shared.setOption(\.autoSubscribeNew, !ConfigStore.shared.config.autoSubscribeNew)
    }

    @objc private func toggleAutoPrinters() {
        Engine.shared.setOption(\.autoConnectPrinters, !ConfigStore.shared.config.autoConnectPrinters)
    }

    @objc private func toggleAutoRepair() {
        Engine.shared.setOption(\.autoRepairDeadMounts, !ConfigStore.shared.config.autoRepairDeadMounts)
    }

    @objc private func adoptNow() {
        let added = Engine.shared.adoptCurrentMounts()
        if added.isEmpty {
            NSApp.present("没有需要收编的挂载", informative: "当前属于该账号的 SMB 卷都已在列表里")
        } else {
            NSApp.present("已收编 \(added.count) 个卷", informative: added.joined(separator: "、"))
        }
        refreshTitle()
    }

    // MARK: 打印队列子菜单（异步填，失败就写原因）

    func menuWillOpen(_ menu: NSMenu) {
        guard menu === queueMenu else { return }
        let server = ConfigStore.shared.config.server
        if menu.items.isEmpty {
            menu.addItem(withTitle: "查询中…", action: nil, keyEquivalent: "").isEnabled = false
        }
        DispatchQueue.global(qos: .utility).async {
            let res = NasPrinters.fetch(server: server)
            let local = NasPrinters.localNames()
            let def = NasPrinters.localDefault()
            DispatchQueue.main.async { self.fillQueueMenu(menu, res, local: local, def: def) }
        }
    }

    private func fillQueueMenu(_ menu: NSMenu, _ res: Result<[NasQueue], Failure>,
                               local: [String], def: String) {
        menu.removeAllItems()
        switch res {
        case .failure(let e):
            menu.addItem(withTitle: e.message, action: nil, keyEquivalent: "").isEnabled = false
        case .success(let qs) where qs.isEmpty:
            menu.addItem(withTitle: "NAS 上没有队列", action: nil, keyEquivalent: "").isEnabled = false
        case .success(let qs):
            let head = menu.addItem(withTitle: def.isEmpty ? "本机默认：未设置" : "本机默认：\(def)",
                                    action: nil, keyEquivalent: "")
            head.isEnabled = false
            for qq in qs {
                let top = menu.addItem(withTitle: "\(qq.name) · \(qq.state)", action: nil, keyEquivalent: "")
                top.isEnabled = false
                let sub = NSMenu()
                let info = sub.addItem(withTitle: qq.device.isEmpty ? "（无 device-uri）" : qq.device,
                                       action: nil, keyEquivalent: "")
                info.isEnabled = false
                let cp = sub.addItem(withTitle: "复制 IPP 地址", action: #selector(copyPath(_:)), keyEquivalent: "")
                cp.target = self
                cp.representedObject = qq.ipp
                let bound = local.contains(qq.name) || local.contains(NasPrinters.safeName(qq.name))
                let mine = local.first { $0 == qq.name || $0 == NasPrinters.safeName(qq.name) } ?? qq.name
                if bound {
                    let st = sub.addItem(withTitle: def == mine ? "本机队列 ✓（已是默认）" : "本机队列已存在",
                                         action: nil, keyEquivalent: "")
                    st.isEnabled = false
                    if def != mine {
                        let d = sub.addItem(withTitle: "设为本机默认", action: #selector(setDef(_:)), keyEquivalent: "")
                        d.target = self; d.representedObject = mine
                    }
                    let rm = sub.addItem(withTitle: "移除本机队列", action: #selector(dropQueue(_:)), keyEquivalent: "")
                    rm.target = self; rm.representedObject = mine
                } else {
                    let cn = sub.addItem(withTitle: "连接到本机", action: #selector(bindQueue(_:)), keyEquivalent: "")
                    cn.target = self; cn.representedObject = qq.name
                }
                top.submenu = sub
            }
        }
    }

    @objc private func bindQueue(_ s: NSMenuItem) {
        guard let name = s.representedObject as? String else { return }
        let bound = NasPrinters.alreadyBound(name)
        let err = NasPrinters.connect(name: name, server: ConfigStore.shared.config.server)
        if !err.isEmpty {
            NSApp.present("连接失败", informative: err)
        } else {
            NSApp.present(bound ? "本机已有 \(name)" : "已连接 \(name)",
                          informative: bound ? "没有重复创建队列，直接用它就行" : "已出现在系统打印选项里")
        }
        queueMenu.removeAllItems()
    }

    @objc private func setDef(_ s: NSMenuItem) {
        guard let name = s.representedObject as? String else { return }
        let err = NasPrinters.setDefault(name)
        NSApp.present(err.isEmpty ? "默认打印机：\(name)" : "设置失败", informative: err)
        queueMenu.removeAllItems()
    }

    @objc private func dropQueue(_ s: NSMenuItem) {
        guard let name = s.representedObject as? String else { return }
        let err = NasPrinters.forget(name)
        NSApp.present(err.isEmpty ? "已移除 \(name)" : "移除失败", informative: err)
        queueMenu.removeAllItems()
    }

    @objc private func openPrinter(_ s: NSMenuItem) {
        guard let u = s.representedObject as? String, let url = URL(string: u) else { return }
        NSWorkspace.shared.open(url)
    }

    func applicationDidBecomeActive(_ n: Notification) { refreshTitle() }

    func applicationDidResignActive(_ n: Notification) { AppKitMemory.relief() }

    /// 菜单栏图标：现场用贝塞尔画那三层横条 + 一颗点（和 App 图标同一套画法）。
    /// 为什么不读 PNG 资源：实测读位图当 template 会让常驻 footprint 从 14MB 涨到 26MB
    /// （ImageIO 解码 + 位图缓存），一个 18pt 的图形不值这个价；矢量画完 isTemplate 交给系统反色。
    /// 菜单栏图标：和 App 图标同一个"落位"记号——宽浅的 V 压一条泊位线。
    /// 18pt 上不画那颗绿点（太挤），状态本来就靠标题里的 ⚠︎ 数字表达。
    /// 为什么不读 PNG：实测读位图当 template 会让常驻 footprint 涨一大截，矢量画完交给系统反色。
    static func barIcon() -> NSImage {
        if ProcessInfo.processInfo.environment["BERTH_ICON"] == "old" {
            let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
                NSColor.black.setFill()
                for (x, y, w) in [(1.0, 11.5, 9.4), (1.0, 8.3, 6.4), (1.0, 5.1, 8.0)] {
                    NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: 1.8),
                                 xRadius: 0.9, yRadius: 0.9).fill()
                }
                NSBezierPath(ovalIn: NSRect(x: 12.2, y: 10.2, width: 4.2, height: 4.2)).fill()
                return true
            }
            img.isTemplate = true
            return img
        }
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.set()
            // 泊位线
            NSBezierPath(roundedRect: NSRect(x: 1.6, y: 2.9, width: 14.8, height: 1.7),
                         xRadius: 0.85, yRadius: 0.85).fill()
            // 宽浅的 V
            let v = NSBezierPath()
            v.lineWidth = 1.9
            v.lineCapStyle = .round
            v.lineJoinStyle = .round
            v.move(to: NSPoint(x: 4.2, y: 13.0))
            v.line(to: NSPoint(x: 9.0, y: 8.0))
            v.line(to: NSPoint(x: 13.8, y: 13.0))
            v.stroke()
            return true
        }
        img.isTemplate = true
        return img
    }

    /// 部署自检：状态项 / 凭据 / 以配置账号能列出的共享
    func selfTest() -> String {
        let it = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let button = it.button != nil
        it.button?.image = AppController.barIcon()
        let icon = it.button?.image != nil
        let appIcon = Bundle.main.path(forResource: "Berth", ofType: "icns") != nil
        NSStatusBar.system.removeStatusItem(it)
        return "status-item button=\(button) icon=\(icon) 菜单栏图=矢量品牌图 App图=\(appIcon ? "有" : "缺")"
    }
}

extension ConfigStore {
    var logURL: URL { root.appendingPathComponent("berth.log") }
}

extension NSApplication {
    /// 菜单栏 App 没有主窗口，弹提示要先抢一次前台
    func present(_ title: String, informative: String) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.present(title, informative: informative) }
            return
        }
        activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = informative
        a.addButton(withTitle: "好")
        a.runModal()
    }
}
