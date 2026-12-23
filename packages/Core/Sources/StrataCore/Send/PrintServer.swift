import Foundation

/// A printer that takes prints over the network, through the program that runs it. Its key is kept apart, in the Keychain.
public struct PrintServer: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case octoPrint, moonraker, prusaLink
        public var title: String { switch self { case .octoPrint: "OctoPrint"; case .moonraker: "Klipper"; case .prusaLink: "PrusaLink" } }
        /// What the secret is called there, and where to find it.
        public var secret: String { self == .prusaLink ? "Password" : "API key" }
        public var hint: String {
            switch self {
            case .octoPrint: "Make a key in OctoPrint under Settings › Application Keys."
            case .moonraker: "For Mainsail and Fluidd, through Moonraker. Most need no key on your own network."
            case .prusaLink: "The password is on the printer, under Settings › Network › PrusaLink."
            }
        }
    }
    public var id = UUID()
    public var kind: Kind
    public var name: String
    public var address: String
    /// Only PrusaLink has one.
    public var user = "maker"
    /// The printer in Strata's library that this is. nil for a connection saved before Strata asked.
    public var printer: String?
    public init(kind: Kind = .octoPrint, name: String = "", address: String = "") { self.kind = kind; self.name = name; self.address = address }

    public var title: String { let n = name.trimmingCharacters(in: .whitespaces); return n.isEmpty ? (base?.host() ?? kind.title) : n }

    /// "192.168.1.20" and "octopi.local:5000" are enough; without https:// it's http, as these programs come.
    public var base: URL? {
        var t = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.contains("://") { t = "http://" + t }
        while t.hasSuffix("/") { t.removeLast() }
        guard let c = URLComponents(string: t), ["http", "https"].contains(c.scheme?.lowercased()), let h = c.host, !h.isEmpty, c.user == nil, c.password == nil, c.query == nil, c.fragment == nil else { return nil }
        return c.url
    }
    func url(_ path: String) throws -> URL {
        guard let base, let u = URL(string: base.absoluteString + path) else { throw Refusal("“\(address)” isn't an address. Type one like 192.168.1.20 or octopi.local.") }
        return u
    }

    /// Whether G-code made for this printer may go there. The wrong printer's G-code can crash a printer or overheat it.
    public enum Match: Sendable { case same, unknown, other }
    public func match(_ name: String) -> Match { printer.map { $0.localizedCaseInsensitiveCompare(name) == .orderedSame ? .same : .other } ?? .unknown }

    /// Itself, if a print can be sent there.
    public func checked() throws -> PrintServer { _ = try url("/"); return self }

    /// Where its key is kept.
    public var keys: KeychainKeys { KeychainKeys(service: "Strata Slicer printer \(id.uuidString)") }
}

/// Talks to a `PrintServer`: checks that it's there, and sends it a file.
public struct PrintSender: Sendable {
    public let server: PrintServer
    private let secret: String?
    public init(_ server: PrintServer, secret: String?) { self.server = server; self.secret = secret?.isEmpty == true ? nil : secret }

    /// Says what answered, or throws why nothing did.
    public func test() async throws -> String {
        switch server.kind {
        case .octoPrint:
            let o = try await json("/api/version")
            guard let t = o["text"] as? String ?? (o["server"] as? String).map({ "OctoPrint \($0)" }) else { throw notIt }
            return "Connected to \(t)."
        case .moonraker:
            guard let r = try await json("/server/info")["result"] as? [String: Any], let state = r["klippy_state"] as? String else { throw notIt }
            return state == "ready" ? "Connected. Klipper is ready." : "Connected, but Klipper says “\(state)”."
        case .prusaLink:
            guard let t = try await json("/api/version")["text"] as? String else { throw notIt }
            return "Connected to \(t)."
        }
    }

    /// Sends the G-code file under `name`, over one with the same name there. Returns whether it started printing.
    public func send(_ file: URL, as name: String, print: Bool, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> Bool {
        if server.kind == .prusaLink {
            let storage = try await firstStorage()
            guard let n = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) else { throw Refusal("The file name can't be sent.") }
            var r = try request("/api/v1/files/\(storage)/\(n)", timeout: 600)
            r.httpMethod = "PUT"
            r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            r.setValue(print ? "?1" : "?0", forHTTPHeaderField: "Print-After-Upload")
            r.setValue("?1", forHTTPHeaderField: "Overwrite")
            _ = try await answer(r, sending: file, progress)
            return print
        }
        let boundary = "strata-\(UUID().uuidString)", body = FileManager.default.temporaryDirectory.appending(path: boundary)
        defer { try? FileManager.default.removeItem(at: body) }
        try Self.form(server.kind == .octoPrint ? [("print", print ? "true" : "false")] : [("root", "gcodes"), ("print", print ? "true" : "false")], file, name, boundary, to: body)
        var r = try request(server.kind == .octoPrint ? "/api/files/local" : "/server/files/upload", timeout: 600)
        r.httpMethod = "POST"
        r.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var o = Self.object(try await answer(r, sending: body, progress))
        if let inner = o["result"] as? [String: Any] { o = inner }
        return print && (o[server.kind == .octoPrint ? "effectivePrint" : "print_started"] as? Bool ?? false)
    }

    // MARK: requests

    private var notIt: Refusal { Refusal("Something answered at \(server.address), but it isn't \(server.kind.title).") }

    func request(_ path: String, timeout: Double = 10) throws -> URLRequest {
        var r = URLRequest(url: try server.url(path), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let secret, server.kind != .prusaLink {
            r.setValue(secret, forHTTPHeaderField: "X-Api-Key")
            if server.kind == .octoPrint { r.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization") }          // what OctoPrint 2 asks for
        }
        return r
    }

    func json(_ path: String) async throws -> [String: Any] {
        Self.object(try await answer(request(path)))
    }
    static func object(_ d: Data) -> [String: Any] { (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:] }

    /// The first storage that can be written to: a USB stick in the printer, or the Raspberry Pi's own.
    private func firstStorage() async throws -> String {
        let all = try await json("/api/v1/storage")["storage_list"] as? [[String: Any]] ?? []
        guard let s = all.first(where: { $0["available"] as? Bool == true && $0["read_only"] as? Bool != true }), let path = s["path"] as? String else { throw Refusal("\(server.title) has nowhere to put the file. Is a USB stick in the printer?") }
        return path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    /// `conflict`: what error 409 means for this request. `within`: the most seconds the whole answer may take.
    func answer(_ r: URLRequest, sending file: URL? = nil, conflict: String? = nil, within: Double? = nil, _ progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> Data {
        let how = URLSessionConfiguration.ephemeral
        if let within { how.timeoutIntervalForResource = within }
        let session = URLSession(configuration: how)
        defer { session.finishTasksAndInvalidate() }
        let d = Delegate(user: server.user, password: server.kind == .prusaLink ? secret : nil, progress: progress), data: Data, response: URLResponse
        do {
            if let file { (data, response) = try await session.upload(for: r, fromFile: file, delegate: d) } else { (data, response) = try await session.data(for: r, delegate: d) }
        }
        catch let e as URLError where e.code != .cancelled { throw Refusal("\(server.title) didn't answer: \(e.localizedDescription)") }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200..<300: return data
        case 300..<400: throw Refusal("\(server.title) points to another address. Type that one instead.")
        case 401, 403: throw Refusal("\(server.title) refused the \(server.kind == .prusaLink ? "user name or password" : "API key").")
        case 409: throw Refusal(conflict ?? "\(server.title) is busy, or is printing a file with this name.")
        case 413, 507: throw Refusal("\(server.title) has no room for this file.")
        default: throw Refusal("\(server.title) answered with error \(status).")
        }
    }

    /// Written to a file, since G-code can be hundreds of MB.
    static func form(_ fields: [(String, String)], _ file: URL, _ name: String, _ boundary: String, to body: URL) throws {
        let safe = name.replacingOccurrences(of: "\"", with: "'").components(separatedBy: .newlines).joined(separator: " ")
        var head = fields.map { "--\(boundary)\r\nContent-Disposition: form-data; name=\"\($0.0)\"\r\n\r\n\($0.1)\r\n" }.joined()
        head += "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(safe)\"\r\nContent-Type: application/octet-stream\r\n\r\n"
        guard FileManager.default.createFile(atPath: body.path, contents: Data(head.utf8), attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        let out = try FileHandle(forWritingTo: body)
        defer { try? out.close() }
        try out.seekToEnd()
        try out.write(contentsOf: Data(contentsOf: file, options: .alwaysMapped))
        try out.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
    }

    private final class Delegate: NSObject, URLSessionTaskDelegate, Sendable {
        let user: String, password: String?, progress: @Sendable (Double) -> Void
        init(user: String, password: String?, progress: @escaping @Sendable (Double) -> Void) { self.user = user; self.password = password; self.progress = progress }
        /// PrusaLink's login. The password itself never goes over the network.
        func urlSession(_: URLSession, task: URLSessionTask, didReceive c: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            guard c.protectionSpace.authenticationMethod == NSURLAuthenticationMethodHTTPDigest else { return c.protectionSpace.authenticationMethod == NSURLAuthenticationMethodHTTPBasic ? (.rejectProtectionSpace, nil) : (.performDefaultHandling, nil) }
            guard let password, c.previousFailureCount == 0 else { return (.rejectProtectionSpace, nil) }
            return (.useCredential, URLCredential(user: user, password: password, persistence: .none))
        }
        /// Never followed: the key would go along to wherever it points.
        func urlSession(_: URLSession, task: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse, newRequest _: URLRequest) async -> URLRequest? { nil }
        func urlSession(_: URLSession, task: URLSessionTask, didSendBodyData _: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
            if totalBytesExpectedToSend > 0 { progress(min(1, Double(totalBytesSent) / Double(totalBytesExpectedToSend))) }
        }
    }
}
