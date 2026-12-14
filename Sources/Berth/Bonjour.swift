import Darwin
import Foundation

struct SMBServer: Hashable {
    let name: String
    let address: String
    let host: String
    let port: Int
    let addresses: Set<String>

    var aliases: Set<String> {
        Set(([address, host] + Array(addresses)).map { SMBAddress.key($0) })
    }

    func matches(_ input: String) -> Bool {
        if SMBAddress.normalized(input) == SMBAddress.normalized(address) { return true }
        guard let parts = SMBAddress.parts(input), (parts.port ?? 445) == port, let inputHost = parts.host else {
            return false
        }
        return aliases.contains(SMBAddress.key(input))
            || SMBAddress.normalized(inputHost) == SMBAddress.normalized(name)
    }
}

enum SMBAddress {
    static func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
    }

    /// Accept a host or smb://host (and an explicit port), never credentials or a share path.
    static func parts(_ input: String) -> URLComponents? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = value.contains("://") ? value : "smb://" + value
        guard var url = URLComponents(string: address),
              url.scheme?.lowercased() == "smb", let host = url.host, !host.isEmpty,
              (url.percentEncodedHost?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                .hasSuffix("._smb._tcp.local") == true
               || !host.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) })),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path.isEmpty || url.path == "/", url.port.map({ (1...65535).contains($0) }) ?? true,
              url.url != nil else { return nil }
        url.scheme = "smb"
        url.path = ""
        return url
    }

    static func url(server: String, account: String, share: String? = nil) -> URL? {
        guard var url = parts(server), !account.isEmpty else { return nil }
        url.user = account
        if let share {
            let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/%"))
            guard !share.isEmpty, let encoded = share.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
            url.percentEncodedPath = "/" + encoded
        }
        return url.url
    }

    static func canonical(_ input: String, among servers: [SMBServer]) -> Result<String, Failure> {
        // Match the service instance first, including names with spaces.
        let key = normalized(input.trimmingCharacters(in: .whitespacesAndNewlines))
        if let service = servers.first(where: { normalized($0.address) == key }) {
            return .success(service.address)
        }
        let matches = servers.filter { $0.matches(input) }
        if matches.count == 1 { return .success(matches[0].address) }
        if matches.count > 1 { return .failure(Failure("这个地址对应多个 SMB 服务，请从发现列表选一项")) }
        guard let url = parts(input), let authority = url.string?.dropFirst("smb://".count) else {
            return .failure(Failure("请输入 NAS 主机名或 IP，或从局域网发现列表选择"))
        }
        return .success(String(authority).trimmingCharacters(in: CharacterSet(charactersIn: ".")))
    }

    static func key(_ address: String) -> String {
        guard let parts = parts(address), let host = parts.host else { return normalized(address) }
        let name = normalized(parts.percentEncodedHost ?? host)
        let port = parts.port ?? 445
        return port == 445 ? name : "\(name):\(port)"
    }
}

/// Short-lived browser. Run on a background thread with its own run loop.
final class BonjourScan: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    private var services: [String: NetService] = [:]
    private var resolved: [String: SMBServer] = [:]
    private var failure: Failure?

    static func scan(seconds: TimeInterval = 2.5) -> Result<[SMBServer], Failure> {
        let scan = BonjourScan()
        let browser = NetServiceBrowser()
        browser.delegate = scan
        browser.searchForServices(ofType: "_smb._tcp.", inDomain: "local.")
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline, scan.failure == nil {
            _ = RunLoop.current.run(mode: .default, before: min(deadline, Date().addingTimeInterval(0.1)))
        }
        browser.stop()
        scan.services.values.forEach { $0.stop() }
        if let failure = scan.failure { return .failure(failure) }
        let results = scan.resolved.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return .success(results)
    }

    private func key(_ service: NetService) -> String {
        SMBAddress.normalized(service.name + "." + service.type + service.domain)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        let id = key(service)
        guard services[id] == nil else { return }
        services[id] = service
        service.delegate = self
        service.resolve(withTimeout: 3)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        let id = key(service)
        services.removeValue(forKey: id)?.stop()
        resolved.removeValue(forKey: id)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        failure = Failure("局域网发现失败，请检查系统设置里的 Berth 局域网权限，或填写 NAS 地址")
    }

    func netServiceDidResolveAddress(_ service: NetService) {
        guard let host = service.hostName, service.port > 0 else { return }
        // Escape instance characters so the service URL and mounted-from name can
        // round-trip through NetAuth and the kernel's percent encoding.
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        guard let instance = service.name.addingPercentEncoding(withAllowedCharacters: allowed) else { return }
        let domain = service.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let address = instance + "._smb._tcp." + domain
        let ips = Set((service.addresses ?? []).compactMap(Self.numericHost))
        resolved[key(service)] = SMBServer(name: service.name, address: address, host: host,
                                           port: service.port, addresses: ips)
    }

    private static func numericHost(_ data: Data) -> String? {
        var storage = sockaddr_storage()
        guard data.count >= MemoryLayout<sockaddr>.size, data.count <= MemoryLayout.size(ofValue: storage) else {
            return nil
        }
        _ = withUnsafeMutableBytes(of: &storage) { data.copyBytes(to: $0) }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let result = withUnsafePointer(to: &storage) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getnameinfo($0, socklen_t(data.count), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            }
        }
        return result == 0 ? String(cString: host) : nil
    }
}
