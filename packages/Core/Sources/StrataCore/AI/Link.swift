import Foundation

/// The private connection between `strata-mcp` and the open app: a Unix socket, one JSON object per line.
public enum Link {
    public struct Request: Codable, Sendable {
        /// Who's calling, like "Claude Code". Comes first.
        public var hello: String?
        public var id: Int?, tool: String?, arguments: [String: JSON]?
        /// Stop working on this one.
        public var cancel: Int?
        public init(hello: String) { self.hello = hello }
        public init(id: Int, tool: String, arguments: [String: JSON]) { self.id = id; self.tool = tool; self.arguments = arguments }
        public init(cancel: Int) { self.cancel = cancel }
    }
    public struct Reply: Codable, Sendable {
        public struct Part: Codable, Sendable { public var text: String?, png: Data? }
        public var id: Int, parts: [Part], failed: Bool
        public init(id: Int, _ content: [ToolContent], failed: Bool = false) {
            self.id = id; self.failed = failed
            parts = content.map { switch $0 { case .text(let t): Part(text: t); case .png(let d): Part(png: d) } }
        }
    }

    static func address(_ path: String) throws -> sockaddr_un {
        var a = sockaddr_un()
        a.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: a.sun_path) else { throw Refusal("The path to Strata's folder is too long: \(path)") }
        withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: bytes) }
        return a
    }
}

/// One end of a connection. Reads on its own thread.
public final class LinkChannel: @unchecked Sendable {
    private let file: Int32
    private let lock = NSLock()
    private var isOpen = true
    private static let longestLine = 64 << 20

    init(_ file: Int32) {
        self.file = file
        var on: Int32 = 1
        setsockopt(file, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
    }
    deinit { Darwin.close(file) }

    /// nil when nobody's listening there.
    public static func connect(_ path: String) throws -> LinkChannel? {
        var a = try Link.address(path)
        let f = socket(AF_UNIX, SOCK_STREAM, 0)
        let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(f, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        if r != 0 { Darwin.close(f); return nil }
        return LinkChannel(f)
    }

    public func send(_ value: some Encodable) {
        guard var d = try? JSONEncoder().encode(value) else { return }
        d.append(10)
        lock.withLock {
            guard isOpen else { return }
            d.withUnsafeBytes { p in
                var at = 0
                while at < p.count {
                    let n = write(file, p.baseAddress! + at, p.count - at)
                    if n < 0 && errno == EINTR { continue }
                    if n <= 0 { shutdown(file, SHUT_RDWR); return }
                    at += n
                }
            }
        }
    }
    public func close() { lock.withLock { if isOpen { isOpen = false; shutdown(file, SHUT_RDWR) } } }

    /// `ended` comes exactly once, after the last line.
    func read<T: Decodable & Sendable>(_: T.Type, each: @escaping @Sendable (T) -> Void, ended: @escaping @Sendable () -> Void) {
        Thread.detachNewThread { [self] in
            var rest = Data(), part = [UInt8](repeating: 0, count: 1 << 16)
            loop: while true {
                let n = Darwin.read(file, &part, part.count)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { break }
                rest.append(contentsOf: part[0..<n])
                while let end = rest.firstIndex(of: 10) {
                    guard let v = try? JSONDecoder().decode(T.self, from: rest[rest.startIndex..<end]) else { break loop }       // not one of ours
                    each(v)
                    rest = Data(rest[(end + 1)...])
                }
                if rest.count > Self.longestLine { break }
            }
            close()
            ended()
        }
    }

    /// Only programs of the same user may talk to the app.
    var isSameUser: Bool {
        var uid = uid_t.max, gid = gid_t.max
        return getpeereid(file, &uid, &gid) == 0 && uid == getuid()
    }
}

/// The app's end.
public final class LinkServer: Sendable {
    private let file: Int32, path: String, inode: ino_t
    private let source: DispatchSourceRead

    public init(path: String, accept: @escaping @Sendable (LinkChannel) -> Void) throws {
        var a = try Link.address(path)
        if try LinkChannel.connect(path) != nil { throw Refusal("Another Strata is already open.") }
        unlink(path)                                        // left over from a crash
        let f = socket(AF_UNIX, SOCK_STREAM, 0)
        // Only this user. Not with umask: that's for the whole process, so a folder made on another thread meanwhile would
        // lose its permissions too. Nobody can connect before listen, so chmod in between leaves no gap.
        let bound = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(f, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard bound == 0, chmod(path, 0o600) == 0, listen(f, 16) == 0 else {
            let why = String(cString: strerror(errno))
            close(f)
            throw Refusal("Couldn't open the connection for AI apps: \(why).")
        }
        _ = fcntl(f, F_SETFL, O_NONBLOCK)
        var s = stat(); stat(path, &s)
        file = f; self.path = path; inode = s.st_ino
        source = DispatchSource.makeReadSource(fileDescriptor: f, queue: .global())
        source.setEventHandler {
            while true {
                let c = Darwin.accept(f, nil, nil)
                guard c >= 0 else { return }
                _ = fcntl(c, F_SETFL, 0)
                let channel = LinkChannel(c)
                if channel.isSameUser { accept(channel) }
            }
        }
        source.setCancelHandler { close(f) }
        source.resume()
    }
    public func stop() {
        source.cancel()
        var s = stat()
        if stat(path, &s) == 0 && s.st_ino == inode { unlink(path) }        // not another Strata's
    }
    deinit { source.cancel() }
}

/// `strata-mcp`'s end.
public final class LinkClient: @unchecked Sendable {
    private let channel: LinkChannel
    private let lock = NSLock()
    private var waiting: [Int: CheckedContinuation<Link.Reply, Error>] = [:], next = 1, ended = false
    public struct Closed: Error {}

    public init?(path: String, hello: String) throws {
        guard let c = try LinkChannel.connect(path) else { return nil }
        channel = c
        c.read(Link.Reply.self) { [weak self] r in self?.take(r.id)?.resume(returning: r) } ended: { [weak self] in self?.end() }
        c.send(Link.Request(hello: hello))
    }
    deinit { channel.close() }

    public var isOpen: Bool { lock.withLock { !ended } }
    private func take(_ id: Int) -> CheckedContinuation<Link.Reply, Error>? { lock.withLock { waiting.removeValue(forKey: id) } }
    private func end() {
        let all = lock.withLock { ended = true; defer { waiting = [:] }; return Array(waiting.values) }
        for c in all { c.resume(throwing: Closed()) }
    }

    public func call(_ tool: String, _ arguments: [String: JSON]) async throws -> Link.Reply {
        let id = lock.withLock { next += 1; return next }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                let open = lock.withLock { if !ended { waiting[id] = c }; return !ended }
                guard open else { return c.resume(throwing: Closed()) }
                channel.send(Link.Request(id: id, tool: tool, arguments: arguments))
                if Task.isCancelled { cancel(id) }
            }
        } onCancel: { cancel(id) }
    }
    private func cancel(_ id: Int) {
        guard let c = take(id) else { return }
        channel.send(Link.Request(cancel: id))
        c.resume(throwing: CancellationError())
    }
}
