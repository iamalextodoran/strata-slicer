import Foundation
import Observation

/// Sends one request to Claude's Messages API. A protocol so tests and window checks can answer instead.
public protocol ChatTransport: Sendable {
    /// The HTTP status and the body that came back.
    func send(_ body: Data, key: String, headers: [String: String]) async throws -> (status: Int, body: Data, retryAfter: Double?)
}

/// The real one: HTTPS to Anthropic, nowhere else.
public struct AnthropicTransport: ChatTransport {
    public init() {}
    public func send(_ body: Data, key: String, headers: [String: String]) async throws -> (status: Int, body: Data, retryAfter: Double?) {
        var r = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!, timeoutInterval: 300)
        r.httpMethod = "POST"; r.httpBody = body
        r.setValue("application/json", forHTTPHeaderField: "content-type")
        r.setValue(key, forHTTPHeaderField: "x-api-key")
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        let (data, response) = try await URLSession.shared.data(for: r)
        let http = response as? HTTPURLResponse
        return (http?.statusCode ?? 0, data, (http?.value(forHTTPHeaderField: "retry-after")).flatMap(Double.init))
    }
}

/// Where the user's own API key is kept.
public protocol ChatKeys: AnyObject, Sendable {
    func read() -> String?
    /// nil removes it.
    func save(_ key: String?) throws
}

/// The Mac's Keychain, only for this app.
public final class KeychainKeys: ChatKeys, @unchecked Sendable {
    private let service: String, account = "Claude API key"
    public init(service: String = "Strata Slicer") { self.service = service }
    private var query: [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account] }
    public func read() -> String? {
        var q = query; q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    public func save(_ key: String?) throws {
        SecItemDelete(query as CFDictionary)
        guard let key, !key.isEmpty else { return }
        var q = query; q[kSecValueData as String] = Data(key.utf8); q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let s = SecItemAdd(q as CFDictionary, nil)
        if s != errSecSuccess { throw Refusal("The Keychain didn't keep the key (\(s)).") }
    }
}

/// For tests and window checks.
public final class MemoryKeys: ChatKeys, @unchecked Sendable {
    private var key: String?
    public init(_ key: String? = nil) { self.key = key }
    public func read() -> String? { key }
    public func save(_ key: String?) throws { self.key = key?.isEmpty == true ? nil : key }
}

/// Strata's own chat with Claude, using the user's own API key. Its tools are the ones AI apps get, run in this process
/// through the same rules: AI control must be on, Stop stops it, and it never writes over anything without the user's yes.
@MainActor @Observable
public final class Chat {
    public enum Model: String, CaseIterable, Sendable {
        case opus = "claude-opus-5-5", sonnet = "claude-sonnet-5-5", haiku = "claude-haiku-5-5"
        public var title: String { switch self { case .opus: "Claude Opus 5.5"; case .sonnet: "Claude Sonnet 5.5"; case .haiku: "Claude Haiku 5.5" } }
        public var short: String { switch self { case .opus: "Opus"; case .sonnet: "Sonnet"; case .haiku: "Haiku" } }
        /// Haiku has no server-side fallback.
        var fallsBack: Bool { self != .haiku }
    }
    public struct Line: Identifiable, Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case you, claude, tool(failed: Bool), problem }
        public let id: Int, kind: Kind, text: String
    }

    public private(set) var lines: [Line] = []
    public private(set) var busy = false
    public var model = Model.opus
    public private(set) var hasKey: Bool
    /// What the last answers cost, in tokens: read from the cache, written to it, and everything else.
    public private(set) var usage = (input: 0, cached: 0, output: 0)

    public static let name = "Claude"
    public static let version = "2026-10-21"
    static let rounds = 40

    /// Only window checks swap it.
    @ObservationIgnored public var transport: any ChatTransport
    @ObservationIgnored private let keys: any ChatKeys
    @ObservationIgnored private let use: (String, [String: JSON]) async -> AIControl.Answer
    @ObservationIgnored private(set) var history: [JSON] = []
    /// The last message is the user's and got no answer: it was stopped or failed. What they say next joins it.
    @ObservationIgnored private(set) var unanswered = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var next = 0
    @ObservationIgnored private let wait: @Sendable (Double) async throws -> Void

    public init(transport: any ChatTransport = AnthropicTransport(), keys: any ChatKeys = KeychainKeys(),
                wait: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
                use: @escaping (String, [String: JSON]) async -> AIControl.Answer) {
        self.transport = transport; self.keys = keys; self.use = use; self.wait = wait
        hasKey = keys.read() != nil
    }

    public func setKey(_ key: String?) throws {
        let k = key?.trimmingCharacters(in: .whitespacesAndNewlines)
        try keys.save(k?.isEmpty == true ? nil : k)
        hasKey = keys.read() != nil
    }

    /// Starts over: Claude forgets the conversation.
    public func clear() { stop(); lines = []; history = []; unanswered = false; usage = (0, 0, 0) }

    public func send(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busy else { return }
        say(.you, text)
        if unanswered, case .object(var last)? = history.last {
            // Merged into the message that got no answer, so turns keep taking turns.
            var content: [JSON] = if case .array(let a)? = last["content"] { a } else if case .string(let s)? = last["content"] { [["type": "text", "text": .string(s)]] } else { [] }
            content.append(["type": "text", "text": .string(text)])
            last["content"] = .array(content); history[history.count - 1] = .object(last)
        } else {
            history.append(["role": "user", "content": .string(text)])
        }
        unanswered = true
        busy = true
        task = Task { await converse(); busy = false; task = nil }
    }

    /// Stops waiting for Claude and whatever tool it's running.
    public func stop() { task?.cancel() }

    /// Waits for the answer, for tests.
    public func finish() async { await task?.value }

    private func say(_ kind: Line.Kind, _ text: String) { lines.append(Line(id: next, kind: kind, text: text)); next += 1 }

    private func converse() async {
        guard let key = keys.read() else { say(.problem, "Add your Anthropic API key first."); return }
        for _ in 0..<Self.rounds {
            if Task.isCancelled { return stopped() }
            let reply: [String: JSON]
            do { reply = try await ask(key) } catch is CancellationError { return stopped() } catch { say(.problem, error.localizedDescription); return }
            if case .object(let u)? = reply["usage"] { count(u) }
            let content: [JSON] = if case .array(let c)? = reply["content"] { c } else { [] }
            let stop = if case .string(let s)? = reply["stop_reason"] { s } else { "" }
            if stop == "refusal" {
                say(.problem, "Claude declined this one. Try asking another way.")
                return                                          // the question stays unanswered, and what comes next joins it
            }
            if !content.isEmpty { history.append(["role": "assistant", "content": .array(content)]); unanswered = false }
            for case .object(let b) in content { if b["type"] == "text", case .string(let t)? = b["text"], !t.isEmpty { say(.claude, t) } }
            let calls = content.compactMap { c -> (id: String, name: String, input: [String: JSON])? in
                guard case .object(let b) = c, b["type"] == "tool_use", case .string(let id)? = b["id"], case .string(let name)? = b["name"] else { return nil }
                if case .object(let i)? = b["input"] { return (id, name, i) } else { return (id, name, [:]) }
            }
            if stop == "max_tokens" {
                say(.problem, "Claude's answer was too long and got cut off.")
                if !calls.isEmpty { answer(calls.map { ($0.id, [.text("Not run: your answer was cut off. Use fewer or shorter calls.")], true) }) ; unanswered = true }
                return
            }
            if stop == "pause_turn" { continue }
            guard stop == "tool_use", !calls.isEmpty else { return }
            var results: [(String, [ToolContent], Bool)] = []
            for c in calls {
                if Task.isCancelled { results.append((c.id, [.text("Not run: the user pressed Stop.")], true)); continue }
                say(.tool(failed: false), Self.words(c.name, c.input))
                let a = await use(c.name, c.input)
                if a.failed, case .text(let t)? = a.content.first { lines[lines.count - 1] = Line(id: lines[lines.count - 1].id, kind: .tool(failed: true), text: lines[lines.count - 1].text + ": " + t) }
                results.append((c.id, a.content, a.failed))
            }
            answer(results)
            unanswered = true
            if Task.isCancelled { return stopped() }
        }
        say(.problem, "Claude kept going for \(Self.rounds) steps, so Strata stopped it here. Say \"go on\" to let it continue.")
    }

    private func stopped() { say(.problem, "Stopped.") }

    private func answer(_ results: [(String, [ToolContent], Bool)]) {
        let blocks: [JSON] = results.map { id, content, failed in
            var parts: [JSON] = content.map {
                switch $0 {
                case .text(let t): ["type": "text", "text": .string(t)]
                case .png(let d): ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": .string(d.base64EncodedString())]]
                }
            }
            if parts.isEmpty { parts = [["type": "text", "text": "Done."]] }
            var b: [String: JSON] = ["type": "tool_result", "tool_use_id": .string(id), "content": .array(parts)]
            if failed { b["is_error"] = true }
            return .object(b)
        }
        history.append(["role": "user", "content": .array(blocks)])
    }

    private func count(_ u: [String: JSON]) {
        func n(_ k: String) -> Int { if case .number(let v)? = u[k] { Int(v) } else { 0 } }
        usage.input += n("input_tokens") + n("cache_creation_input_tokens"); usage.cached += n("cache_read_input_tokens"); usage.output += n("output_tokens")
    }

    /// One request, tried again when Anthropic is busy.
    private func ask(_ key: String) async throws -> [String: JSON] {
        let body = try Self.encoder.encode(request())
        var headers = ["anthropic-version": Self.version]
        if model.fallsBack { headers["anthropic-beta"] = "server-side-fallback-2026-07-01" }
        for attempt in 0...2 {
            let r: (status: Int, body: Data, retryAfter: Double?)
            do { r = try await transport.send(body, key: key, headers: headers) }
            catch let e as URLError where e.code == .cancelled { throw CancellationError() }
            catch is CancellationError { throw CancellationError() }
            catch let e as URLError where attempt < 2 && [.timedOut, .networkConnectionLost].contains(e.code) { try await wait(2 * Double(attempt + 1)); continue }
            catch { throw Refusal("Couldn't reach Anthropic: \(error.localizedDescription)") }
            if r.status == 200, case .object(let o)? = try? JSONDecoder().decode(JSON.self, from: r.body) { return o }
            if [429, 500, 502, 503, 529].contains(r.status) && attempt < 2 { try await wait(min(r.retryAfter ?? 3 * Double(attempt + 1), 30)); continue }
            throw Refusal(Self.problem(r.status, r.body))
        }
        throw Refusal("Anthropic is busy. Try again in a minute.")
    }

    static func problem(_ status: Int, _ body: Data) -> String {
        var message = ""
        if case .object(let o)? = try? JSONDecoder().decode(JSON.self, from: body), case .object(let e)? = o["error"], case .string(let m)? = e["message"] { message = m }
        switch status {
        case 401: return "Anthropic didn't accept the key. Check it, or make a new one at platform.claude.com."
        case 403: return "This key can't use \(message.isEmpty ? "that model" : "it: \(message)")."
        case 429: return "Too many requests for this key right now. Try again in a minute."
        case 529, 500, 502, 503: return "Anthropic is busy. Try again in a minute."
        case 400 where message.localizedCaseInsensitiveContains("credit balance"): return "The key's account is out of credits. Add some under Billing at platform.claude.com."
        default: return message.isEmpty ? "Anthropic answered with error \(status)." : message
        }
    }

    static let encoder: JSONEncoder = { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; return e }()

    /// Everything before the messages is the same every time, and keys are sorted, so the cache keeps working.
    func request() -> JSON {
        var r: [String: JSON] = [
            "model": .string(model.rawValue), "max_tokens": 16000,
            "system": [["type": "text", "text": .string(Self.system)]],
            "tools": .array(Self.tools),
            "messages": .array(history),
            "output_config": ["effort": "medium"],
            "cache_control": ["type": "ephemeral"],
        ]
        if model.fallsBack { r["fallbacks"] = "default" }
        return .object(r)
    }

    static let system = ToolSpec.instructions + " " + """
        You're in the chat panel inside Strata's own window, talking with the user. \
        Answer in a few short sentences, plainly, with the numbers that matter. They see every change on screen, so don't describe what they can see. \
        Tools that fail say why: tell the user, and don't try to get around Strata's rules.
        """

    static let tools: [JSON] = ToolSpec.all.map { ["name": .string($0.name), "description": .string($0.summary), "input_schema": $0.schema] }

    static func words(_ tool: String, _ a: [String: JSON]) -> String {
        guard let spec = ToolSpec.all.first(where: { $0.name == tool }) else { return tool }
        return spec.readOnly ? spec.title : AIControl.words(tool, a)
    }
}
