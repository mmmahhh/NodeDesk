import Foundation

enum UploadError: Error, Equatable, LocalizedError {
    case noKey
    case tooLarge(String)
    case tooMany
    case unsupported(String)
    case unreadable(String)
    case redirected
    case server(String)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .noKey: "还没有填写 NodeImage API Key（设置 → 图床）"
        case .tooLarge(let name): "\(name) 超过 \(NodeImageClient.maxBytes / 1_000_000) MB"
        case .tooMany: "一次最多上传 \(NodeImageClient.maxFiles) 张"
        case .unsupported(let name): "\(name) 不是支持的图片格式（png / jpg / gif / webp）"
        case .unreadable(let name): "读不到 \(name)"
        case .redirected: "图床返回了跳转，已拒绝（不会把 Key 发到别的地址）"
        case .server(let message): "图床：\(message)"
        case .badResponse: "图床返回的内容看不懂"
        }
    }
}

/// 读进内存的待上传图片
struct UploadFile: Sendable, Equatable {
    let name: String
    let mime: String
    let data: Data

    static let types = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp"]

    /// 在后台逐个读文件；读取期间持有沙盒授权，读完立即释放。每个文件单独成败，坏的不影响好的。
    static func read(_ urls: [URL]) async throws -> [Result<UploadFile, UploadError>] {
        guard urls.count <= NodeImageClient.maxFiles else { throw UploadError.tooMany }
        return await Task.detached(priority: .userInitiated) { urls.map(readOne) }.value
    }

    static func readOne(_ url: URL) -> Result<UploadFile, UploadError> {
        let name = url.lastPathComponent
        guard let mime = types[url.pathExtension.lowercased()] else { return .failure(.unsupported(name)) }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        // 只接受普通文件；拿不到大小也拒绝
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize else { return .failure(.unreadable(name)) }
        guard size <= NodeImageClient.maxBytes else { return .failure(.tooLarge(name)) }
        // 实际读取量也封顶：检查之后文件变大了也最多读 maxBytes + 1 字节
        guard let handle = try? FileHandle(forReadingFrom: url) else { return .failure(.unreadable(name)) }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: NodeImageClient.maxBytes + 1) else { return .failure(.unreadable(name)) }
        guard data.count <= NodeImageClient.maxBytes else { return .failure(.tooLarge(name)) }
        guard !data.isEmpty else { return .failure(.unreadable(name)) }
        return .success(UploadFile(name: name, mime: mime, data: data))
    }
}

/// NodeSeek 官方图床。独立的 ephemeral 会话：不带 cookie、不缓存、拒绝所有跳转，Key 只发往 api.nodeimage.com。
final class NodeImageClient: Sendable {
    static let endpoint = URL(string: "https://api.nodeimage.com/api/upload")!
    static let maxBytes = 10_000_000
    static let maxFiles = 9

    private let session: URLSession

    init(configuration: URLSessionConfiguration = .ephemeral) {
        let config = configuration
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.timeoutIntervalForRequest = 60
        let box = DelegateBox()
        session = URLSession(configuration: config, delegate: box, delegateQueue: nil)
    }

    /// 上传一张，返回图片直链。写请求不重试。
    func upload(_ file: UploadFile, key: String) async throws -> URL {
        let boundary = "NodeDesk-\(UUID().uuidString)"
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "X-API-Key")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let body = Self.multipart(file, boundary: boundary)
        let (data, response) = try await session.upload(for: request, from: body)
        guard let http = response as? HTTPURLResponse else { throw UploadError.badResponse }
        if (300..<400).contains(http.statusCode) { throw UploadError.redirected }
        return try Self.imageURL(from: data, status: http.statusCode)
    }

    static func multipart(_ file: UploadFile, boundary: String) -> Data {
        let safeName = file.name.replacingOccurrences(of: "\"", with: "_").replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
        var d = Data()
        d.append(Data("--\(boundary)\r\n".utf8))
        d.append(Data("Content-Disposition: form-data; name=\"image\"; filename=\"\(safeName)\"\r\n".utf8))
        d.append(Data("Content-Type: \(file.mime)\r\n\r\n".utf8))
        d.append(file.data)
        d.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return d
    }

    /// 返回体结构未实测：依次找常见字段里的 https 链接；找不到就把站点的提示报出来
    static func imageURL(from data: Data, status: Int) throws -> URL {
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let message = (json?["message"] as? String) ?? (json?["error"] as? String)
        // 失败响应里即使带了链接也不采用
        if !(200..<300).contains(status) || json?["success"] as? Bool == false {
            throw UploadError.server(message.flatMap { $0.isEmpty ? nil : $0 } ?? "HTTP \(status)")
        }
        let paths: [[String]] = [["links", "direct"], ["links", "url"], ["url"], ["data", "url"], ["data", "links", "direct"], ["image", "url"]]
        for path in paths {
            var node: Any? = json
            for key in path { node = (node as? [String: Any])?[key] }
            if let s = node as? String, let url = URL(string: s), url.scheme == "https", url.host?.isEmpty == false {
                return url
            }
        }
        if let message, !message.isEmpty { throw UploadError.server(message) }
        throw UploadError.badResponse
    }
}

/// 拒绝所有跳转：Key 和图片不会被带到别的地址
private final class DelegateBox: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}
