import Foundation
import Network

/// 다운로드 목록에 있는 파일만 내 아이폰·아이패드에 내주는 작은 HTTP 서버 (2026-12-27, MacFiles.swift 참고).
/// 원격 제어(MacRemoteHost)가 켜져 있는 동안만 연다. GET(Range)·HEAD·DELETE(휴지통으로)만 알고, 서명이 맞지 않으면 403.
/// 파일 경로는 주소로 받지 않는다 — 항목 이름과 번호로 목록에서 찾으므로 다른 파일에는 닿을 수 없다
nonisolated final class MacFileServer: @unchecked Sendable {
    static let shared = MacFileServer()

    private static let secretKey = "fileServer.secret"
    private static let portKey = "fileServer.port"
    private let queue = DispatchQueue(label: "irayer.fileserver")
    private let lock = NSLock()
    private var listener: NWListener?
    private var port: UInt16?
    /// 내주는 동안 맥이 저절로 잠들지 않게 (마지막 요청 뒤 2분까지)
    private var activity: NSObjectProtocol?
    private var activityEnd: DispatchWorkItem?

    /// 폰과 나누는 비밀 키 (처음 한 번 만든다)
    private let secret: String = {
        if let saved = UserDefaults.standard.string(forKey: secretKey) { return saved }
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let made = Data(bytes).base64EncodedString()
        UserDefaults.standard.set(made, forKey: secretKey)
        return made
    }()

    private init() {}

    /// 폰에 알릴 접속할 곳 (아직 안 열렸으면 nil)
    var endpoint: MacFileEndpoint? {
        guard let port = lock.withLock({ port }) else { return nil }
        let addresses = Self.addresses()
        return addresses.isEmpty ? nil : MacFileEndpoint(addresses: addresses, port: port, secret: secret)
    }

    func start() {
        queue.async { self.open(preferSaved: true) }
    }

    func stop() {
        queue.async {
            self.listener?.stateUpdateHandler = nil
            self.listener?.cancel()
            self.listener = nil
            self.lock.withLock { self.port = nil }
        }
    }

    /// 지난번 포트를 먼저 쓰고(폰이 아는 곳 그대로), 이미 쓰이면 아무 포트나
    private func open(preferSaved: Bool) {
        guard listener == nil else { return }
        let saved = UInt16(clamping: UserDefaults.standard.integer(forKey: Self.portKey))
        let wanted = preferSaved && saved > 0 ? NWEndpoint.Port(rawValue: saved) ?? .any : .any
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        guard let listener = try? NWListener(using: parameters, on: wanted) else { return retry(preferSaved: preferSaved) }
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: self.queue)
            self.receive(connection, buffer: Data())
        }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self, let listener, listener === self.listener else { return }
            switch state {
            case .ready:
                guard let port = listener.port?.rawValue else { return }
                self.lock.withLock { self.port = port }
                UserDefaults.standard.set(Int(port), forKey: Self.portKey)
            case .failed:
                listener.cancel()
                self.listener = nil
                self.lock.withLock { self.port = nil }
                self.retry(preferSaved: preferSaved)
            default: break
            }
        }
        listener.start(queue: queue)
    }

    private func retry(preferSaved: Bool) {
        queue.asyncAfter(deadline: .now() + (preferSaved ? 0.5 : 10)) { self.open(preferSaved: false) }
    }

    // MARK: - 요청

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 << 10) { [weak self] data, _, isComplete, error in
            guard let self else { return connection.cancel() }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
                let rest = Data(buffer[end.upperBound...])
                Task {
                    // 같은 연결로 다음 요청을 이어 받는다
                    if await self.respond(connection, head: head) { self.receive(connection, buffer: rest) } else { connection.cancel() }
                }
            } else if isComplete || error != nil || buffer.count > 64 << 10 {
                connection.cancel()
            } else {
                self.receive(connection, buffer: buffer)
            }
        }
    }

    /// 답하고, 연결을 이어 써도 되면 true
    private func respond(_ connection: NWConnection, head: String) async -> Bool {
        let lines = head.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ").map(String.init)
        guard parts.count == 3 else { return false }
        let (method, path) = (parts[0], parts[1])
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        // 본문이 있는 요청은 쓰지 않는다
        guard Int64(headers["content-length"] ?? "0") == 0, headers["transfer-encoding"] == nil else {
            _ = await reply(connection, 400)
            return false
        }
        guard ["GET", "HEAD", "DELETE"].contains(method) else { return await reply(connection, 405) }
        guard isAllowed(method: method, path: path, headers: headers) else { return await reply(connection, 403) }
        let time = headers[MacFileProtocol.timeHeader.lowercased()] ?? ""
        if path == MacFileProtocol.pingPath {
            return await reply(connection, 200, body: Data(MacFileProtocol.signature(secret: secret, method: "PONG", path: path, time: time).utf8))
        }
        // <항목>/<번호>/<이름> — 셋 다 목록과 맞아야 준다
        let names = path.dropFirst(MacFileProtocol.root.count).split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
        guard names.count == 3, let index = Int(names[1]),
              let file = await WebDownloadStatus.shared.file(names[0], index: index, name: names[2]) else { return await reply(connection, 404) }
        if method == "DELETE" {
            let done = await WebDownloadStatus.shared.trash(names[0], index: index, name: names[2])
            return await reply(connection, done ? 204 : 500)
        }
        return await send(connection, file: file, range: headers["range"], headOnly: method == "HEAD")
    }

    private func isAllowed(method: String, path: String, headers: [String: String]) -> Bool {
        guard let time = headers[MacFileProtocol.timeHeader.lowercased()], let seconds = TimeInterval(time),
              let signature = headers[MacFileProtocol.signatureHeader.lowercased()] else { return false }
        let age = Date.now.timeIntervalSince1970 - seconds
        let lifetime = method == "DELETE" ? MacFileProtocol.deleteLifetime : MacFileProtocol.readLifetime
        guard age < lifetime, age > -MacFileProtocol.deleteLifetime else { return false }
        return MacFileProtocol.isValid(signature, secret: secret, method: method, path: path, time: time)
    }

    private func send(_ connection: NWConnection, file: URL, range: String?, headOnly: Bool) async -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file), let end = try? handle.seekToEnd() else { return await reply(connection, 404) }
        defer { try? handle.close() }
        let size = Int64(end)
        var start: Int64 = 0
        var last = size - 1
        var status = 200
        var extra = "Accept-Ranges: bytes\r\n"
        if let range {
            guard let wanted = Self.range(range, size: size) else {
                return await reply(connection, 416, extra: "Content-Range: bytes */\(size)\r\n")
            }
            (start, last) = wanted
            status = 206
            extra += "Content-Range: bytes \(start)-\(last)/\(size)\r\n"
        }
        let length = max(0, last - start + 1)
        guard await write(connection, Self.head(status, length: length, type: "application/octet-stream", extra: extra)) else { return false }
        guard !headOnly else { return true }
        do {
            try handle.seek(toOffset: UInt64(start))
            var left = length
            while left > 0 {
                stayAwake()
                guard let data = try handle.read(upToCount: Int(min(left, 512 << 10))), !data.isEmpty,
                      await write(connection, data) else { return false }
                left -= Int64(data.count)
            }
            return true
        } catch {
            return false
        }
    }

    /// "bytes=시작-끝" · "bytes=시작-" · "bytes=-끝에서" (한 구간만)
    private static func range(_ text: String, size: Int64) -> (Int64, Int64)? {
        guard text.hasPrefix("bytes="), !text.contains(",") else { return nil }
        let parts = text.dropFirst(6).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        if parts[0].isEmpty {
            guard let count = Int64(parts[1]), count > 0, size > 0 else { return nil }
            return (max(0, size - count), size - 1)
        }
        guard let start = Int64(parts[0]), start >= 0, start < size else { return nil }
        guard !parts[1].isEmpty else { return (start, size - 1) }
        guard let end = Int64(parts[1]), end >= start else { return nil }
        return (start, min(end, size - 1))
    }

    private func reply(_ connection: NWConnection, _ status: Int, body: Data = Data(), extra: String = "") async -> Bool {
        await write(connection, Self.head(status, length: Int64(body.count), type: "text/plain", extra: extra) + body)
    }

    private static func head(_ status: Int, length: Int64, type: String, extra: String) -> Data {
        // 204 에는 길이를 쓰지 않는다
        let size = status == 204 ? "" : "Content-Length: \(length)\r\nContent-Type: \(type)\r\n"
        return Data("HTTP/1.1 \(status) iRayer\r\n\(size)\(extra)Cache-Control: no-store\r\n\r\n".utf8)
    }

    private func write(_ connection: NWConnection, _ data: Data) async -> Bool {
        await withCheckedContinuation { continuation in
            connection.send(content: data, completion: .contentProcessed { continuation.resume(returning: $0 == nil) })
        }
    }

    // MARK: - 안쪽

    private func stayAwake() {
        queue.async {
            if self.activity == nil {
                self.activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "아이폰·아이패드로 파일을 보내는 중")
            } else if let end = self.activityEnd, !end.isCancelled {
                end.cancel()
            }
            let end = DispatchWorkItem {
                guard let activity = self.activity else { return }
                ProcessInfo.processInfo.endActivity(activity)
                self.activity = nil
            }
            self.activityEnd = end
            self.queue.asyncAfter(deadline: .now() + 120, execute: end)
        }
    }

    /// 이 맥의 IPv4 주소들 (유선·Wi-Fi 먼저, VPN 도)
    private static func addresses() -> [String] {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return [] }
        defer { freeifaddrs(pointer) }
        var found: [(name: String, ip: String)] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: entry.pointee.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("utun") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            guard !ip.hasPrefix("127."), !ip.hasPrefix("169.254.") else { continue }
            found.append((name, ip))
        }
        return found.sorted { ($0.name.hasPrefix("en") ? 0 : 1, $0.name, $0.ip) < ($1.name.hasPrefix("en") ? 0 : 1, $1.name, $1.ip) }.map(\.ip)
    }
}
