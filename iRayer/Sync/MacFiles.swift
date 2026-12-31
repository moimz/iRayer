import CryptoKit
import Foundation

/// 맥이 받은 파일을 폰에서 재생·이동·삭제 (2026-12-27, 사용자: SMB 를 켜는 것은 너무 무겁다).
/// - 맥 iRayer 안의 작은 HTTP 서버(MacFileServer)가 다운로드 목록에 있는 파일만 내준다. 맥의 공유 설정은 필요 없다
/// - 접속할 곳(주소·포트·비밀 키)은 보낸편지함(RemoteMailbox, 내 iCloud)으로만 나눈다
/// - 비밀 키는 네트워크로 보내지 않는다: 요청마다 "방법 + 경로 + 시각" 을 HMAC 으로 서명한 머리글을 붙인다
/// - 주소: http://맥:포트/irayer-mac/<항목>/<몇 번째 파일>/<파일 이름>. 평범한 HTTP(GET+Range·HEAD·DELETE)라
///   재생(DirectReader)·파일 이동(TransferCenter)이 WebDAV 파일처럼 그대로 쓴다
nonisolated struct MacFileEndpoint: Codable, Equatable {
    var addresses: [String]
    var port: UInt16
    var secret: String
}

nonisolated enum MacFileProtocol {
    static let root = "/irayer-mac/"
    static let pingPath = root + "ping"
    static let timeHeader = "X-iRayer-File-Time"
    static let signatureHeader = "X-iRayer-File-Signature"
    /// 재생은 처음 만든 머리글을 끝까지 쓰므로 길게, 삭제는 엿본 요청을 다시 보내지 못하게 짧게
    static let readLifetime: TimeInterval = 24 * 3600
    static let deleteLifetime: TimeInterval = 120

    static func signature(secret: String, method: String, path: String, time: String) -> String {
        let key = SymmetricKey(data: Data(secret.utf8))
        return Data(HMAC<SHA256>.authenticationCode(for: Data("\(method)\n\(path)\n\(time)".utf8), using: key)).base64EncodedString()
    }

    static func isValid(_ signature: String, secret: String, method: String, path: String, time: String) -> Bool {
        guard let code = Data(base64Encoded: signature) else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(code, authenticating: Data("\(method)\n\(path)\n\(time)".utf8),
                                                      using: SymmetricKey(data: Data(secret.utf8)))
    }

    /// 맥 서버의 파일 주소인지 (맥 주소는 바뀔 수 있어 이어보기 목록에는 남기지 않는다)
    static func isMacFile(_ url: URL) -> Bool {
        url.scheme == "http" && url.path(percentEncoded: true).hasPrefix(root)
    }
}

/// 맥이 받은 파일 하나 (경로는 올리지 않는다)
nonisolated struct MacDownloadFile: Codable, Equatable {
    var name: String
    var size: Int64
}

#if os(iOS)
/// 폰 쪽: 맥 서버를 찾아 파일 주소를 만든다
@MainActor
final class MacFiles {
    static let shared = MacFiles()

    enum Failure: LocalizedError {
        case unreachable(String)
        case missing
        case unknownFile

        var errorDescription: String? {
            switch self {
            case .unreachable(let mac): "‘\(mac)’에 연결할 수 없습니다. 같은 네트워크인지, 맥에서 iRayer 와 원격 제어가 켜져 있는지 확인하세요."
            case .missing: "맥에서 파일을 찾을 수 없습니다. 이동했거나 삭제한 파일입니다."
            case .unknownFile: "파일 위치를 알 수 없는 항목입니다. 맥의 iRayer 를 업데이트한 뒤 다운로드한 항목부터 사용할 수 있습니다."
            }
        }
    }

    private static let storeKey = "macFiles.endpoints"
    /// 맥마다 마지막으로 안 접속할 곳
    private var endpoints: [String: MacFileEndpoint] = [:]
    /// "주소:포트" → 비밀 키 (요청에 서명할 때)
    private var secrets: [String: String] = [:]
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 4
        return URLSession(configuration: configuration)
    }()

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.storeKey),
           let saved = try? JSONDecoder().decode([String: MacFileEndpoint].self, from: data) { endpoints = saved }
    }

    /// 맥 서버로 가는 요청이면 서명을 붙인다 (RemoteAccess.request 가 부른다)
    func sign(_ request: inout URLRequest) {
        guard let url = request.url, MacFileProtocol.isMacFile(url), let host = url.host(), let port = url.port,
              let secret = secrets["\(host):\(port)"] else { return }
        let time = String(Int(Date.now.timeIntervalSince1970))
        request.setValue(time, forHTTPHeaderField: MacFileProtocol.timeHeader)
        request.setValue(MacFileProtocol.signature(secret: secret, method: request.httpMethod ?? "GET",
                                                   path: url.path(percentEncoded: true), time: time),
                         forHTTPHeaderField: MacFileProtocol.signatureHeader)
    }

    /// 이 항목의 파일들 (맥에 연결되고 파일이 있는지까지 확인한다)
    func items(key: String, entry: MacDownloadEntry) async throws -> [FileItem] {
        guard let files = entry.files, !files.isEmpty else { throw Failure.unknownFile }
        let base = try await base(of: entry)
        let id = String(key.dropFirst(entry.macID.count + 1))
        var result: [FileItem] = []
        for (index, file) in files.enumerated() {
            let url = base.appending(path: id).appending(path: String(index)).appending(path: file.name, directoryHint: .notDirectory)
            guard let size = try await size(of: url, mac: entry.macName) else { continue }
            result.append(FileItem(url: url, serverID: nil, isDirectory: false, size: size))
        }
        guard !result.isEmpty else { throw Failure.missing }
        return result
    }

    /// 맥에서 모두 없어졌는지 (이동을 마친 뒤 목록에서 뺄지). 연결이 안 되면 모르니 false
    func areGone(_ items: [FileItem]) async -> Bool {
        do {
            for item in items where try await size(of: item.url, mac: "") != nil { return false }
            return true
        } catch {
            return false
        }
    }

    /// 파일 크기, 없으면 nil
    private func size(of url: URL, mac: String) async throws -> Int64? {
        let response: HTTPURLResponse?
        do {
            response = try await session.data(for: RemoteAccess.request(url, serverID: nil, method: "HEAD")).1 as? HTTPURLResponse
        } catch {
            throw Failure.unreachable(mac)
        }
        if response?.statusCode == 404 { return nil }
        guard let response, response.statusCode == 200 else { throw Failure.unreachable(mac) }
        return response.expectedContentLength
    }

    /// 닿는 주소를 찾는다: 아는 곳부터, 안 되면 iCloud 에서 새로 읽어서
    private func base(of entry: MacDownloadEntry) async throws -> URL {
        if let known = endpoints[entry.macID], let url = await reach(known) { return url }
        if let fresh = await RemoteMailbox.outbox(entry.macID)?.server, fresh != endpoints[entry.macID] {
            endpoints[entry.macID] = fresh
            UserDefaults.standard.set(try? JSONEncoder().encode(endpoints), forKey: Self.storeKey)
            if let url = await reach(fresh) { return url }
        }
        throw Failure.unreachable(entry.macName)
    }

    /// 주소마다 한꺼번에 물어 가장 먼저 답한 곳. 답에도 서명이 있어 같은 주소의 다른 기기를 맥으로 여기지 않는다
    private func reach(_ endpoint: MacFileEndpoint) async -> URL? {
        let session = session
        let found = await withTaskGroup(of: String?.self) { group in
            for address in endpoint.addresses {
                secrets["\(address):\(endpoint.port)"] = endpoint.secret
                guard let url = URL(string: "http://\(address):\(endpoint.port)\(MacFileProtocol.pingPath)") else { continue }
                let request = RemoteAccess.request(url, serverID: nil)
                let time = request.value(forHTTPHeaderField: MacFileProtocol.timeHeader) ?? ""
                group.addTask {
                    guard let (data, response) = try? await session.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200,
                          MacFileProtocol.isValid(String(decoding: data, as: UTF8.self), secret: endpoint.secret, method: "PONG",
                                                  path: MacFileProtocol.pingPath, time: time) else { return nil }
                    return address
                }
            }
            for await address in group {
                if let address {
                    group.cancelAll()
                    return Optional(address)
                }
            }
            return nil
        }
        return found.flatMap { URL(string: "http://\($0):\(endpoint.port)\(MacFileProtocol.root)") }
    }
}
#endif
