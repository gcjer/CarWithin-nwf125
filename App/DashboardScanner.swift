import Foundation

/// 局域网车机扫描器。
///
/// 有些车机的 IP 不是网关地址（例如手机是 192.168.1.2，车机可能是 .1、.3 或别的），
/// 靠网关推断猜不到。这里对 /24 网段做并发 TCP 探测，并对 10930 端口发 PXC 探针，
/// 只有回了 `0x70000011` 的设备才判定为车机，避免把路由器之类误报进来。
final class DashboardScanner {

    /// 一台被发现的设备。
    struct Hit: Equatable {
        let ip: String
        /// 开放的端口，按 10930 → 10920 顺序。
        let ports: [UInt16]
        /// 10930 上回应了 PXC 探针（`0x70000010` → `0x70000011`）。
        let pxcConfirmed: Bool

        var summary: String { ports.map(String.init).joined(separator: " / ") }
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
    ///   - localIP: 本机地址，用于绑定源地址
    ///   - progress: (已完成, 总数)
    func scan(prefix: String,
              localIP: String,
              concurrency: Int = 40,
              connectTimeout: TimeInterval = 0.35,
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
                    var confirmed = false

                    // 先探测 10930 并做 PXC 握手；这一步就决定了它是不是车机。
                    if self.probePXC(ip: ip, localIP: localIP, timeout: connectTimeout) {
                        confirmed = true
                        open.append(10930)
                        // 车机一般同时开着媒体与视频端口，补测一下方便确认。
                        for port in [UInt16(10922), 10921, 10920] {
                            if self.canConnect(ip: ip, port: port, localIP: localIP, timeout: connectTimeout) {
                                open.append(port)
                            }
                        }
                    } else if self.canConnect(ip: ip, port: 10930, localIP: localIP, timeout: connectTimeout) {
                        // 10930 开着但不回探针：可能是别的服务，先记下来但不标记为车机。
                        open.append(10930)
                    }

                    if !open.isEmpty {
                        let entry = Hit(ip: ip, ports: open, pxcConfirmed: confirmed)
                        resultLock.lock(); found.append(entry); resultLock.unlock()
                        DispatchQueue.main.async { hit(entry) }
                    }

                    resultLock.lock(); finished += 1; let done = finished; resultLock.unlock()
                    DispatchQueue.main.async { progress(done, total) }
                }
            }

            group.wait()
            resultLock.lock()
            let snapshot = found.sorted {
                if $0.pxcConfirmed != $1.pxcConfirmed { return $0.pxcConfirmed }
                return $0.ip.compare($1.ip, options: .numeric) == .orderedAscending
            }
            resultLock.unlock()
            DispatchQueue.main.async { completion(snapshot) }
        }
    }

    /// 连 10930，发 `0x70000010`，看是否收到 `0x70000011`。
    private func probePXC(ip: String, localIP: String, timeout: TimeInterval) -> Bool {
        guard let socket = try? TailingSocket.create() else { return false }
        defer { socket.close() }
        guard (try? socket.connect(localIP: localIP, remoteIP: ip, port: 10930, timeout: timeout)) != nil else {
            return false
        }
        guard let frame = try? TailingProtocol.control(0x70000010) else { return false }
        guard (try? socket.write(frame, timeout: 0.6)) != nil else { return false }
        // 控制帧头 16 字节：command(4) size(4) xor(4) identifier(4)，小端。
        guard let head = try? socket.readExactly(16, timeout: 0.9, waitForFirstByte: true), head.count == 16 else {
            return false
        }
        return head.uint32LE(0) == 0x70000011
    }

    private func canConnect(ip: String, port: UInt16, localIP: String, timeout: TimeInterval) -> Bool {
        do {
            let socket = try TailingSocket.create()
            defer { socket.close() }
            try socket.connect(localIP: localIP, remoteIP: ip, port: port, timeout: timeout)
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
