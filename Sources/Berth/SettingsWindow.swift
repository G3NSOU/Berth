import AppKit
import Foundation

final class SettingsWindow: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let serverField = NSTextField()
    private let accountField = NSTextField()
    private let passField = NSSecureTextField()
    private let status = NSTextField(labelWithString: "")
    private let listStack = NSStackView()
    private var rows: [(share: String, connect: NSButton, hidden: NSButton)] = []
    private var topStack: NSStackView?
    private let detected = NSPopUpButton()
    private lazy var scanButton = NSButton(title: "重新发现", target: self, action: #selector(scanNetwork))
    private lazy var listButton = NSButton(title: "① 核对共享", target: self, action: #selector(discover))
    private lazy var saveButton = NSButton(title: "② 保存并保持连接", target: self, action: #selector(save(_:)))
    private var servers: [SMBServer] = []
    private var scanning = false
    private var checked: (input: String, server: String, account: String, password: String, keepExisting: Bool)?


    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 660),
                          styleMask: [.titled, .closable, .resizable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "Berth 设置 · 让 NAS 共享一直连着"
        window.delegate = self
        window.isReleasedWhenClosed = false
        build()
        reload()
    }

    func reload() {
        let c = ConfigStore.shared.config
        serverField.stringValue = c.server
        accountField.stringValue = c.account
        passField.stringValue = ""
        checked = nil
        clearRows()
        if Keychain.password(server: c.server, account: c.account) != nil {
            status.stringValue = "登录钥匙串已有凭据，密码可以留空"
        } else if Engine.shared.hasCredentials() {
            status.stringValue = "升级后请重新填一次 NAS 密码并保存，供电脑重启后自动核对共享"
        } else {
            status.stringValue = "请填写你的 NAS 密码，保存时写入登录钥匙串"
        }
    }

    func makeKeyAndOrderFront(_ s: Any?) {
        window.center()
        window.makeKeyAndOrderFront(s)
        scanNetwork()
    }

    /// --dump-ui：不显示窗口，只把排版跑一遍并打印文案（自查用）
    func layoutForCheck() {
        guard let content = window.contentView else { print("没有 contentView"); return }
        content.layoutSubtreeIfNeeded()
        print("window \(Int(window.frame.width))x\(Int(window.frame.height))  "
              + "content \(Int(content.frame.width))x\(Int(content.frame.height))")
        func dump(_ vs: [NSView], _ d: Int) {
            for v in vs {
                if let l = v as? NSTextField, !l.stringValue.isEmpty {
                    print(String(repeating: "  ", count: d) + "文本: " + l.stringValue)
                } else if let b = v as? NSButton, !b.title.isEmpty {
                    print(String(repeating: "  ", count: d) + "按钮: \(b.title)  ⟵ \(b.toolTip ?? "无")")
                }
                dump(v.subviews, d + 1)
            }
        }
        dump(topStack.map { [$0] } ?? [], 0)
        print("状态行: \(status.stringValue)")
        addRow(share: "示例共享", comment: "备注", connected: true, hidden: false, mounted: true)
        addRow(share: "一个很长的共享名字用来测试会不会截断", comment: "很长的备注很长的备注很长的备注",
               connected: false, hidden: true, mounted: false)
        content.layoutSubtreeIfNeeded()
        for r in rows {
            print("行: \(r.share) 连接=\(r.connect.state == .on ? "勾" : "空") 静默=\(r.hidden.state == .on ? "勾" : "空")  "
                  + "宽 \(Int(r.connect.frame.width))x\(Int(r.connect.frame.height)) tip=\((r.connect.toolTip ?? "").prefix(14))")
        }
        print("列表高 \(Int(listStack.frame.height))，行 \(rows.count)")
        if let t = topStack {
            let need = t.frame.height + 10 + 170 + 32
            print("顶部块高 \(Int(t.frame.height))（y=\(Int(t.frame.minY))），scroll 实际 \(Int(listStack.enclosingScrollView?.frame.height ?? 0))，"
                  + "内容需要 \(Int(need)) / 窗口内容 \(Int(content.frame.height)) → \(need <= content.frame.height + 0.5 ? "不冲突" : "会挤压")")
        }
    }

    // MARK: 布局

    private func build() {
        let top = NSStackView()
        top.orientation = .vertical
        top.alignment = .leading
        top.spacing = 6
        top.translatesAutoresizingMaskIntoConstraints = false

        func row(_ label: String, _ field: NSTextField, _ placeholder: String) -> NSStackView {
            let r = NSStackView()
            r.orientation = .horizontal
            r.spacing = 8
            let t = NSTextField(labelWithString: label)
            t.alignment = .right
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: 330).isActive = true
            field.placeholderString = placeholder
            field.toolTip = placeholder
            r.addArrangedSubview(t)
            r.addArrangedSubview(field)
            return r
        }
        func note(_ s: String, bold: Bool = false) -> NSTextField {
            let l = NSTextField(wrappingLabelWithString: s)
            l.font = bold ? NSFont.boldSystemFont(ofSize: 11) : NSFont.systemFont(ofSize: 11)
            l.textColor = .secondaryLabelColor
            l.isSelectable = false
            l.translatesAutoresizingMaskIntoConstraints = false
            l.widthAnchor.constraint(equalToConstant: 392).isActive = true
            return l
        }

        listButton.toolTip = "用你的账号获取 NAS 当前提供的共享"
        saveButton.toolTip = "保存勾选的共享，登录或重连时先核对共享是否存在"
        saveButton.keyEquivalent = "\r"
        status.lineBreakMode = .byWordWrapping
        status.maximumNumberOfLines = 3
        status.textColor = .secondaryLabelColor
        status.font = NSFont.systemFont(ofSize: 11)
        status.translatesAutoresizingMaskIntoConstraints = false
        status.widthAnchor.constraint(equalToConstant: 392).isActive = true

        top.addArrangedSubview(brandRow())
        detected.target = self
        detected.action = #selector(selectServer)
        detected.widthAnchor.constraint(equalToConstant: 295).isActive = true
        detected.addItem(withTitle: "正在准备局域网发现…")
        let lookup = NSStackView(views: [detected, scanButton])
        lookup.orientation = .horizontal
        top.addArrangedSubview(lookup)
        top.addArrangedSubview(row("NAS 地址", serverField, "从上面选择，或填写管理员提供的主机名 / IP"))
        top.addArrangedSubview(row("飞牛账号", accountField, "你的飞牛登录账号"))
        top.addArrangedSubview(row("密码", passField, "只存进你的登录钥匙串；留空使用已存凭据"))
        let btns = NSStackView(views: [listButton, saveButton])
        btns.orientation = .horizontal
        btns.spacing = 10
        top.addArrangedSubview(btns)
        top.addArrangedSubview(status)
        top.addArrangedSubview(note("③ 勾「连接」＝保持常驻；勾「静默」＝不显示在桌面和访达侧栏，"
                                    + "挂在 ~/Library/Application Support/Berth/mounts/ 下。", bold: true))

        topStack = top

        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 3
        listStack.translatesAutoresizingMaskIntoConstraints = false

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = listStack
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 170).isActive = true

        let content = NSView()
        content.addSubview(top)
        content.addSubview(scroll)
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            top.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            top.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -16),
            scroll.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
        ])
        window.contentView = content
    }

    /// 窗口顶部的品牌行：App 图标 + 名字版本，让人确认"就是这个程序"
    private func brandRow() -> NSStackView {
        let iv = NSImageView()
        iv.image = SettingsWindow.brandIcon()
        iv.imageScaling = .scaleProportionallyUpOrDown
        iv.widthAnchor.constraint(equalToConstant: 44).isActive = true
        iv.heightAnchor.constraint(equalToConstant: 44).isActive = true
        iv.setAccessibilityLabel("Berth 图标")
        let name = NSTextField(labelWithString: "Berth \(AppInfo.version) (\(AppInfo.build))")
        name.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        let sub = NSTextField(labelWithString: "让飞牛共享一直连着 · 菜单栏常驻")
        sub.font = NSFont.systemFont(ofSize: 11)
        sub.textColor = .secondaryLabelColor
        let texts = NSStackView(views: [name, sub])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 1
        let r = NSStackView(views: [iv, texts])
        r.orientation = .horizontal
        r.alignment = .centerY
        r.spacing = 10
        return r
    }

    /// 优先读包里的 Berth.icns；拿不到退回系统给本 App 解析出的图标
    static func brandIcon() -> NSImage {
        if let p = Bundle.main.path(forResource: "Berth", ofType: "icns"),
           let img = NSImage(contentsOfFile: p) { return img }
        return NSApp.applicationIconImage
    }

    private func addRow(share: String, comment: String, connected: Bool, hidden: Bool, mounted: Bool) {
        let r = NSStackView()
        r.orientation = .horizontal
        r.spacing = 8
        let c = NSButton(checkboxWithTitle: share, target: nil, action: nil)
        c.state = connected ? .on : .off
        c.toolTip = (mounted ? "现在挂着\n" : "现在没挂\n") + "勾选＝让 Berth 保持这个卷一直连着"
        let h = NSButton(checkboxWithTitle: "静默", target: nil, action: nil)
        h.state = hidden ? .on : .off
        h.toolTip = "勾上：挂到 Berth 的私有目录，桌面/访达侧栏不出现\n不勾：挂到 /Volumes/<共享名>"
        let st = NSTextField(labelWithString: mounted ? "已挂" : (connected ? "待挂" : "—"))
        st.font = NSFont.systemFont(ofSize: 10)
        st.textColor = mounted ? .systemGreen : (connected ? .systemOrange : .tertiaryLabelColor)
        st.widthAnchor.constraint(equalToConstant: 30).isActive = true
        let lab = NSTextField(labelWithString: comment)
        lab.font = NSFont.systemFont(ofSize: 10)
        lab.textColor = .tertiaryLabelColor
        lab.lineBreakMode = .byTruncatingTail
        r.addArrangedSubview(c)
        r.addArrangedSubview(h)
        r.addArrangedSubview(st)
        r.addArrangedSubview(lab)
        c.widthAnchor.constraint(equalToConstant: 200).isActive = true
        listStack.addArrangedSubview(r)
        rows.append((share, c, h))
    }

    // MARK: 动作

    private var input: String { serverField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var account: String { accountField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func clearRows() {
        rows.removeAll()
        for view in listStack.arrangedSubviews {
            listStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
    }

    @objc private func scanNetwork() {
        guard !scanning else { return }
        scanning = true
        scanButton.isEnabled = false
        detected.removeAllItems()
        detected.addItem(withTitle: "正在查找局域网 SMB 设备…")
        DispatchQueue.global(qos: .userInitiated).async {
            let result = BonjourScan.scan()
            DispatchQueue.main.async {
                self.scanning = false
                self.scanButton.isEnabled = true
                self.detected.removeAllItems()
                switch result {
                case .failure(let failure):
                    self.servers = []
                    self.detected.addItem(withTitle: "局域网发现不可用")
                    self.detected.toolTip = failure.message
                case .success(let servers):
                    self.servers = servers
                    self.detected.toolTip = "选择与访达「网络」中相同的 SMB 设备"
                    self.detected.addItem(withTitle: servers.isEmpty ? "未发现 SMB 设备，可手动输入" : "从局域网选择 NAS")
                    for server in servers {
                        let item = NSMenuItem(title: "\(server.name) · \(server.host.trimmingCharacters(in: CharacterSet(charactersIn: ".")))",
                                              action: nil, keyEquivalent: "")
                        item.representedObject = server.address
                        self.detected.menu?.addItem(item)
                    }
                    if let match = servers.firstIndex(where: { $0.matches(self.input) }) {
                        self.detected.selectItem(at: match + 1)
                    }
                }
            }
        }
    }

    @objc private func selectServer() {
        guard let address = detected.selectedItem?.representedObject as? String else { return }
        serverField.stringValue = address
        checked = nil
        clearRows()
        status.stringValue = "已选择 NAS，核对共享后即可勾选"
    }

    @objc private func discover() {
        let input = self.input
        let account = self.account
        let password = passField.stringValue
        guard !input.isEmpty, !account.isEmpty else {
            status.stringValue = "请选择或填写 NAS 地址，并填写你的 NAS 账号"
            return
        }
        listButton.isEnabled = false
        saveButton.isEnabled = false
        checked = nil
        status.stringValue = "正在获取这个账号当前可见的共享…"
        DispatchQueue.global(qos: .userInitiated).async {
            let servers = (try? BonjourScan.scan().get()) ?? []
            let configured = ConfigStore.shared.config
            let result = SMBAddress.canonical(input, among: servers).flatMap { server in
                Discoverer.shares(server: server, account: account, password: password.isEmpty ? nil : password)
                    .map { (server, $0) }
            }
            DispatchQueue.main.async {
                self.listButton.isEnabled = true
                self.saveButton.isEnabled = true
                guard self.input == input, self.account == account, self.passField.stringValue == password else {
                    self.status.stringValue = "连接信息已修改，请重新核对共享"
                    return
                }
                self.clearRows()
                switch result {
                case .failure(let error):
                    self.status.stringValue = error.message
                case .success(let (server, shares)):
                    let previousServer = try? SMBAddress.canonical(configured.server, among: servers).get()
                    let sameServer = previousServer.map { SMBAddress.key($0) == SMBAddress.key(server) } ?? false
                    let sameIdentity = sameServer && account.caseInsensitiveCompare(configured.account) == .orderedSame
                    var cfg = configured
                    cfg.server = server
                    cfg.account = account
                    let table = Mounts.table()
                    let scope = Engine.shared.mountScope(for: cfg, in: table, servers: servers)
                    let previous = sameIdentity ? Dictionary(configured.volumes.map { ($0.share.lowercased(), $0) },
                                                               uniquingKeysWith: { first, _ in first }) : [:]
                    for share in shares.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
                        let spec = previous[share.name.lowercased()]
                        self.addRow(share: share.name, comment: share.comment,
                                    connected: spec?.enabled ?? false, hidden: spec?.hidden ?? false,
                                    mounted: scope.path(forShare: share.name, in: table) != nil)
                    }
                    self.serverField.stringValue = server
                    self.checked = (server, server, account, password, sameIdentity)
                    let current = Set(shares.map { $0.name.lowercased() })
                    let missing = previous.values.filter { $0.enabled && !current.contains($0.share.lowercased()) }.count
                    self.status.stringValue = missing == 0
                        ? "这个账号可见 \(shares.count) 个共享。勾选需要常驻的卷。"
                        : "这个账号可见 \(shares.count) 个共享。另有 \(missing) 个常驻共享暂不可见，恢复后会自动连接。"
                }
            }
        }
    }

    @objc private func save(_ sender: Any?) {
        guard let checked, checked.input == input, checked.account == account,
              checked.password == passField.stringValue else {
            status.stringValue = "请先核对共享，再保存勾选"
            return
        }
        if !checked.password.isEmpty,
           Keychain.store(server: checked.server, account: checked.account, password: checked.password) != errSecSuccess {
            status.stringValue = "写入登录钥匙串失败，请确认钥匙串已解锁后再保存"
            return
        }
        let selections = rows.map { VolumeSpec(share: $0.share, hidden: $0.hidden.state == .on, enabled: $0.connect.state == .on) }
        guard Engine.shared.save(server: checked.server, account: checked.account,
                                 selections: selections, keepExisting: checked.keepExisting) else {
            status.stringValue = "保存配置失败，请检查 Berth 配置目录的写入权限"
            return
        }
        passField.stringValue = ""
        self.checked = (checked.server, checked.server, checked.account, "", true)
        status.stringValue = "已保存。每次补挂前会核对 NAS 当前共享列表。"
    }
}
