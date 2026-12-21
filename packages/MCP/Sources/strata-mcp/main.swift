import AppKit
import Foundation
import MCP
import StrataCore

// AI apps start this program and talk to it over stdin and stdout. It passes everything on to the open Strata app,
// which decides what's allowed. It can do nothing by itself, so it can list its tools even when the app is closed.

/// The connection to the app. Comes back by itself after the app was closed and opened again.
actor App {
    private var link: LinkClient?, linkName = ""

    func call(_ tool: String, _ arguments: [String: JSON], from client: String) async throws -> Link.Reply {
        if let l = link, l.isOpen, linkName == client {} else { link = try await connect(client); linkName = client }
        do { return try await link!.call(tool, arguments) } catch is LinkClient.Closed {
            link = nil
            throw Refusal("Strata was closed while working on this. Try again: it opens by itself.")
        }
    }

    private func connect(_ client: String) async throws -> LinkClient {
        if let l = try LinkClient(path: Home.socket.path, hello: client) { return l }
        guard let app = Self.bundle else { throw Refusal("Strata isn't open. Ask the user to open Strata Slicer, then try again.") }
        // Opens behind what the user is doing.
        let how = NSWorkspace.OpenConfiguration()
        how.activates = false
        if Home.isTest { how.environment = ["STRATA_HOME": Home.folder.path]; how.createsNewApplicationInstance = true }
        _ = try? await NSWorkspace.shared.openApplication(at: app, configuration: how)
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(100))
            if let l = try LinkClient(path: Home.socket.path, hello: client) { return l }
        }
        throw Refusal("Strata didn't open. Ask the user to open Strata Slicer, then try again.")
    }

    /// The app this program sits in.
    private static let bundle: URL? = {
        var f = (Bundle.main.executableURL ?? URL(filePath: CommandLine.arguments[0])).resolvingSymlinksInPath()
        while f.path != "/" { if f.pathExtension == "app" { return f }; f.deleteLastPathComponent() }
        return nil
    }()
}

extension Value {
    init(_ j: JSON) {
        self = switch j {
        case .null: .null
        case .bool(let v): .bool(v)
        case .number(let v): Int(exactly: v).map { .int($0) } ?? .double(v)
        case .string(let v): .string(v)
        case .array(let v): .array(v.map { Value($0) })
        case .object(let v): .object(v.mapValues { Value($0) })
        }
    }
    var json: JSON { get throws { try JSONDecoder().decode(JSON.self, from: JSONEncoder().encode(self)) } }
}

let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
let app = App()
let server = Server(info: Implementation(name: "strata-slicer", version: version, title: "Strata Slicer"), instructions: ToolSpec.instructions)
for spec in ToolSpec.all {
    let tool = Tool(name: spec.name, description: spec.summary, inputSchema: Value(spec.schema), title: spec.title,
                    annotations: .init(title: spec.title, readOnlyHint: spec.readOnly, destructiveHint: false, openWorldHint: false))
    await server.addTool(tool) { arguments, context in
        let who = context.clientInfo.map { $0.title ?? $0.name } ?? "An AI"
        let reply: Link.Reply
        do { reply = try await app.call(spec.name, try arguments.mapValues { try $0.json }, from: who) } catch let e as Refusal { return .text(e.errorDescription ?? "", isError: true) }
        return CallTool.Result(content: reply.parts.map { $0.png.map { .image($0, mimeType: "image/png") } ?? .text($0.text ?? "") }, isError: reply.failed)
    }
}

do {
    try await server.start(transport: StdioTransport())
    try await server.waitUntilFinished()
} catch {
    FileHandle.standardError.write(Data("strata-mcp: \(error)\n".utf8))
    exit(1)
}
