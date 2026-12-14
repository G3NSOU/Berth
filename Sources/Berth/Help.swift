import AppKit
import Foundation

/// 菜单里的"使用说明"和发给管理员的"诊断"文本都从这里出，避免两处说法不一致
enum Help {
    static let text = """
    Berth 只做一件事：把你选中的飞牛（NAS）共享一直挂在 Mac 上，断线、重启、唤醒后自动挂回来。
    它不改网络设置、不要管理员密码，密码只存在你自己账号的「登录钥匙串」里。

    第一次打开被"无法验证开发者"拦住
    这个 App 没做苹果公证（要付费开发者账号），只做了本机签名，所以 Gatekeeper 会拦一次。三种放行任选：
      A. 在「应用程序」里右键 Berth.app →「打开」→ 再点一次「打开」（做一次就够）
      B. 双击后去「系统设置 → 隐私与安全性」底部点「仍要打开」
      C. 终端执行：xattr -dr com.apple.quarantine /Applications/Berth.app
    右键打开还提示"已损坏" = 文件在拷贝途中被动过，重新拿一份 zip 或 dmg。

    第一次用
    1. 打开设置，从发现列表里选择 NAS，也可手动填写主机名或 IP。
       发现到唯一对应的 Bonjour 服务时，Berth 会统一使用该服务名。
    2. 填自己的 NAS 账号，点「① 核对共享」。初次使用时填一次密码。
    3. 勾选想常驻的共享，点「② 保存并保持连接」。需要时在菜单勾选「登录时启动」。
    从 1.0 升级后，请在设置里重新填一次密码并保存，以便从没有现成 SMB 会话的状态自动连接。
    自动补挂前会获取当前账号可见的共享。暂不可见的共享保留原勾选，重新出现时会补挂。
    旧的访达服务器收藏可以从边栏移除，正在使用的挂载应等工作完成后再弹出。
    找不到菜单栏图标（被刘海挡住）：再双击一次 Berth.app，已运行的实例会自己弹出设置窗口。

    菜单栏图标什么意思
    ● 无字 = 勾选的卷全挂着
    ⚠︎3 = 有卷没挂上，数字是已挂好的数量；点开能看到每个失败卷的原因
    — = 一个都没挂（或还没勾选共享）
    鼠标停在图标上会写出当前状态。

    菜单里各项的意思
    ●/○/⏸ 卷名：点开有路径、「在访达中打开」、「弹出」。⏸ 表示你手动弹出过，8 小时内不自动重挂。
    「NAS 上有 N 个共享你还没挂」：只是提醒。点里面的名字才会挂上并加入常驻——默认绝不自动挂，
        因为一台 NAS 上往往有你不想碰的盘。
    「现在就把没挂的补上」：立刻比对一次（平时每 30 秒自动做，这个按钮只是提前触发）。
    「飞牛打印队列」：列出 NAS 上的打印机；没接到本机的可以一键接上，不需要管理员密码。
    「静默挂载」：卷挂到 ~/Library/Application Support/Berth/mounts/<共享名>，
        不在 /Volumes、桌面、访达侧栏出现；清爽，但按 /Volumes 写死路径的脚本要改。

    扩展（默认都偏保守）
    新共享直接自动挂载：关。开着 = NAS 上一出现你有权限的新共享就自动挂上。
    自动把飞牛打印机接到本机：按需开；本机已有同名队列时不会重复创建。
    卡死卷尝试安全弹出：关。连续 3 次探针超时时尝试弹出，系统拒绝时保留原挂载。

    出问题怎么办
    1. 菜单 →「诊断…」，把弹出来的内容截图发给管理员，一次就能定位。
    2. 菜单 →「查看日志」，里面记着每次挂载的成功/失败与原因。
    3. 命令行（同样的信息）：
       /Applications/Berth.app/Contents/MacOS/Berth --selftest
       同样的程序里还有 --status（每个卷现状）、--verify（配置与实际是否一致）、
       --adopt（把你手动挂好的卷收进列表）、--new-shares（列未纳管的共享）。
    4. 找不到菜单栏图标（被刘海挡住）：再双击一次 Berth.app，已运行的实例会自己弹出设置窗口。

    不会做的事
    不会以 root 或管理员身份枚举共享（只按你填的账号去问 NAS）、不会装特权 helper、
    不会卸载不在你列表里的卷、不会改任何网络配置（设默认打印机那种本机打印设置除外）、
    不会把密码写进任何配置文件。
    """

    /// 给管理员看的一页诊断；里面的 smbutil/ipptool 会阻塞几秒，所以要在后台线程调
    static func diag() -> String {
        let cfg = ConfigStore.shared.config
        var out: [String] = []
        out.append("Berth \(AppInfo.version) (\(AppInfo.build)) · macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        out.append("服务器 \(cfg.server) · 账号 \(cfg.account)")
        out.append("登录钥匙串：" + (Engine.shared.hasCredentials() ? "已有该账号凭据" : "缺凭据 → 设置里填一次密码"))
        out.append("登录自启：" + (Engine.shared.launchesAtLogin ? "已开" : "未开"))
        let st = Engine.shared.states
        var lines: [String] = []
        for s in st {
            let p = s.path
            lines.append("  " + (p == nil ? "○ " : "● ") + s.spec.share
                         + (s.spec.hidden ? " [静默]" : "")
                         + "  " + (p ?? (s.note.isEmpty ? "未挂载" : s.note)))
        }
        out.append("常驻 \(st.filter { $0.mounted }.count)/\(st.count) 个卷：")
        out.append(contentsOf: lines.isEmpty ? ["  (没勾选共享)"] : lines)
        let fresh = Engine.shared.pendingNewShares
        out.append("未纳管的共享：" + (fresh.isEmpty ? "无" : "\(fresh.count) 个（\(fresh.prefix(4).joined(separator: "、"))）"))
        switch Discoverer.shares(server: cfg.server, account: cfg.account) {
        case .success(let sh): out.append("以该账号可访问的共享：\(sh.filter { $0.kind == "Disk" }.count) 个")
        case .failure(let f): out.append("列共享失败：" + f.message)
        }
        switch NasPrinters.fetch(server: cfg.server) {
        case .success(let qs):
            let def = NasPrinters.localDefault()
            out.append("飞牛队列 \(qs.count) 个：" + qs.map { "\($0.name)·\($0.state)" }.joined(separator: "，")
                 + "；本机默认：" + (def.isEmpty ? "未设置" : def))
        case .failure(let f):
            out.append("飞牛打印队列： " + f.message)
        }
        out.append("配置 " + ConfigStore.shared.root.path + "/config.json")
        return out.joined(separator: "\n")
    }
}

/// 只读文本窗（使用说明 / 诊断都用它，按需创建，关掉就释放）
final class TextViewer: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let view: NSTextView

    init(title: String, body: String) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 520),
                          styleMask: [.titled, .closable, .resizable],
                          backing: .buffered, defer: false)
        view = NSTextView(frame: NSRect(x: 0, y: 0, width: 560, height: 520))
        super.init()
        window.title = title
        window.isReleasedWhenClosed = false
        window.delegate = self

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = view
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.isEditable = false
        view.isRichText = false
        view.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        view.string = body

        let copy = NSButton(title: "复制全文", target: self, action: #selector(doCopy))
        let close = NSButton(title: "关闭", target: window, action: #selector(NSWindow.performClose(_:)))
        copy.keyEquivalent = "\u{1f}"
        let spacer = NSView()
        spacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        let iv = NSImageView()
        iv.image = SettingsWindow.brandIcon()
        iv.imageScaling = .scaleProportionallyUpOrDown
        iv.widthAnchor.constraint(equalToConstant: 22).isActive = true
        iv.heightAnchor.constraint(equalToConstant: 22).isActive = true
        let bar = NSStackView(views: [iv, spacer, copy, close])
        bar.orientation = .horizontal
        bar.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(scroll)
        content.addSubview(bar)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: content.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bar.topAnchor, constant: -8),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            bar.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
            bar.heightAnchor.constraint(equalToConstant: 24),
        ])
        window.contentView = content
    }

    @objc private func doCopy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(view.string, forType: .string)
        window.title = window.title.hasSuffix("（已复制）") ? window.title : window.title + "（已复制）"
    }

    func setBody(_ text: String) { view.string = text }

    var onClose: (() -> Void)?
    func windowWillClose(_ n: Notification) { onClose?() }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        window.center()
        window.makeKeyAndOrderFront(nil)
    }
}
