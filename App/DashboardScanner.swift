import Foundation

/// 局域网车机扫描器。
///
/// 有些车机的 IP 不是网关地址（例如手机是 192.168.1.2，车机可能是 .1、.3 或别的），
/// 靠推断猜不到。这里直接对 /24 网段做并发 TCP 探测，找出开着 PXC 端口的设备。
///
/// 只做 TCP 连接检测，不发应用层数据，避免影响车机状态。
final class DashboardScanner {

    /// 一台被发现的设备。
    struct Hit: Equatable {
        let ip: String
        /// 开放的端口，从 10930 到 10920 降序排列。
        let ports: [UInt16]

        var summary: String { ports.map(String.init).joined(separator: " / ") }
        /// 有 10930 说明它响应 PXC 探针，基本可确认是车机。
        var looksLikeDashboard: Bool { ports.contains(10930) }
    }

    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
    }

    private var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }; return cancelled
    }

    /// 扫描一个 /24 网段。
    /// - Parameters:
    ///   - prefix: 前三段，例如 "192.168.1"
    ///   - localIP: 本机地址，用于绑定源地址（车机可能只接受同网段连接）
    ///   - ports: 要探测的端口，默认 PXC 常用端口
    func scan(prefix: String,
              localIP: String,
              ports: [UInt16] = [10930, 10922, 10921, 10920],
              concurrency: Int = 48,
              timeout: TimeInterval = 0.35,
              progress: @escaping (Int, Int) -> Void,
              hit: @escaping (Hit) -> Void,
              completion: @escaping ([Hit]) -> Void) {
        lock.lock(); cancelled = false; lock.unlock()

        let hosts = Array(2...254)
        let total = hosts.count
        var found: [Hit] = []
        let resultLock = NSLock()
        var finished = 0

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let semaphore = DispatchSemaphore(value: concurrency)
            let group = DispatchGroup()

            for host in hosts {
                semaphore.wait()
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    defer { semaphore.signal(); group.leave() }
                    guard !self.isCancelled else { return }

                    let ip = "\(prefix).\(host)"
                    var open: [UInt16] = []
                    // 逐个端口探测；10930 连通就基本能确认是车机，后面的端口仅作补充信息。
                    for port in ports {
                        if self.canConnect(ip: ip, port: port, localIP: localIP, timeout: timeout) {
                            open.append(port)
                        }
                        if self.isCancelled { break }
                    }

                    if !open.isEmpty {
                        let entry = Hit(ip: ip, ports: open)
                        resultLock.lock(); found.append(entry); resultLock.unlock()
                        DispatchQueue.main.async { hit(entry) }
                    }

                    resultLock.lock(); finished += 1; let done = finished; resultLock.unlock()
                    DispatchQueue.main.async { progress(done, total) }
                }
            }

            group.wait()
            resultLock.lock()
            let snapshot = found.sorted { $0.ip.compare($1.ip, options: .numeric) == .orderedAscending }
            resultLock.unlock()
            DispatchQueue.main.async { completion(snapshot) }
        }
    }

    /// 尝试建立一次 TCP 连接（不做应用层握手）。
    private func canConnect(ip: String, port: UInt16, localIP: String, timeout: TimeInterval) -> Bool {
        do {
            let socket = try TailingSocket.connect(localIP: localIP, remoteIP: ip, port: port, timeout: timeout)
            socket.close()
            return true
        } catch {
            return false
        }
    }

    /// 从本机地址推出 /24 前缀，例如 192.168.1.2 -> "192.168.1"。
    static func subnetPrefix(of ip: String) -> String? {
        let parts = ip.split(separator: ".")
        guard parts.count == 4 else { return nil }
        return parts.prefix(3).joined(separator: ".")
    }
}
