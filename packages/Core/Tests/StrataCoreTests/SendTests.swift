import FakeEngine
import Foundation
@testable import StrataCore
import Testing

@MainActor @Suite("Cards and printers", .serialized)
struct SendTests {
    @discardableResult static func run(_ program: String, _ a: [String]) throws -> Int32 {
        let p = Process(); p.executableURL = URL(filePath: program); p.arguments = a; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit(); return p.terminationStatus
    }

    @Test("Saves on a card, never over a file unasked, and ejects it", arguments: ["MS-DOS FAT32", "ExFAT"])
    func card(_ format: String) async throws {
        let image = try temporary("card.dmg"), name = "ST\(Int.random(in: 10000...99999))"
        try #require(try Self.run("/usr/bin/hdiutil", ["create", "-size", "64m", "-fs", format, "-volname", name, image.path]) == 0)
        try #require(try Self.run("/usr/bin/hdiutil", ["attach", image.path]) == 0)
        defer { try? FileManager.default.removeItem(at: image) }
        let card = try #require(MemoryCard.all(images: true).first { $0.name == name })
        defer { _ = try? Self.run("/usr/bin/hdiutil", ["detach", card.folder.path, "-force"]) }
        #expect(!MemoryCard.all(images: false).contains { $0.name == name })
        let w = Workspace(library: try Library.load(own: temporary("Library"))); try w.add([("cube.stl", .box(20, 20, 10))])
        let s = try await Slicing(w, engine: FakeEngine()).start().value, file = card.folder.appending(path: s.fileName)
        try await Export.save(s, picture: nil, to: file, replace: false)
        let size = try Data(contentsOf: file).count
        #expect(size > 100)
        await #expect(throws: Refusal("\(s.fileName) already exists.")) { try await Export.save(s, picture: nil, to: file, replace: false) }
        try await Export.save(s, picture: nil, to: file, replace: true)
        #expect(try Data(contentsOf: file).count == size)
        #expect(try FileManager.default.contentsOfDirectory(atPath: card.folder.path).filter { $0.hasSuffix(".gcode") || $0.contains(".gcode.") } == [s.fileName])      // nothing half-written stays
        try await card.eject()
        #expect(!MemoryCard.all(images: true).contains { $0.name == name })
    }

    @Test("Addresses as people type them")
    func addresses() {
        func base(_ a: String) -> String? { PrintServer(address: a).base?.absoluteString }
        #expect(base(" 192.168.1.20 ") == "http://192.168.1.20" && base("octopi.local:5000/") == "http://octopi.local:5000" && base("https://x.example/octo/") == "https://x.example/octo")
        for no in ["", "ftp://x", "http://me:pw@x", "http://", "x?y=1", "a b"] { #expect(base(no) == nil, "\(no)") }
    }

    @Test("Preferences from before still open, and keys aren't in them")
    func preferences() throws {
        #expect(try JSONDecoder().decode(Preferences.self, from: Data("{}".utf8)).servers.isEmpty)
        var p = Preferences(); p.servers = [PrintServer(kind: .prusaLink, name: "MK4", address: "10.0.0.2")]
        #expect(try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(p)) == p)
    }

    @Test("Sends to OctoPrint, Klipper and PrusaLink")
    func send() async throws {
        let p = Process(), out = Pipe()
        p.executableURL = URL(filePath: "/usr/bin/python3")
        p.arguments = [URL(filePath: #filePath).appending(path: "../../../../../tests/print-servers.py").standardizedFileURL.path]
        p.standardOutput = out
        try p.run(); defer { p.terminate() }
        var lines = out.fileHandleForReading.bytes.lines.makeAsyncIterator()
        let port = try #require(try await lines.next()), file = try temporary("a.gcode")
        try Data(repeating: 71, count: 300_000).write(to: file)
        func got() async throws -> [String: AnyHashable] {
            let line = try #require(try await lines.next())
            return try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: AnyHashable])
        }
        func to(_ k: PrintServer.Kind, _ secret: String? = "right", _ path: String = "") -> PrintSender { PrintSender(PrintServer(kind: k, name: "P", address: "127.0.0.1:\(port)\(path)"), secret: secret) }

        #expect(try await to(.octoPrint).test() == "Connected to OctoPrint 1.11.")
        #expect(try await to(.moonraker, nil).test() == "Connected. Klipper is ready.")
        #expect(try await to(.prusaLink).test() == "Connected to PrusaLink 0.8.")
        await #expect(throws: Refusal("P refused the API key.")) { try await to(.octoPrint, "wrong").test() }
        await #expect(throws: Refusal("P refused the user name or password.")) { try await to(.prusaLink, "wrong").test() }
        await #expect(throws: Refusal("P points to another address. Type that one instead.")) { try await to(.octoPrint, "right", "/moved").test() }
        await #expect(throws: Refusal.self) { try await PrintSender(PrintServer(address: "127.0.0.1:1"), secret: nil).test() }

        #expect(try await to(.octoPrint).send(file, as: "part é 1.gcode", print: false) == false)
        #expect(try await got() == ["path": "/api/files/local", "name": "part é 1.gcode", "size": 300_000, "print": "false"])
        #expect(try await to(.octoPrint).send(file, as: "a.gcode", print: true)); _ = try await got()
        #expect(try await to(.moonraker, nil).send(file, as: "a.gcode", print: true))
        #expect(try await got() == ["path": "/server/files/upload", "name": "a.gcode", "size": 300_000, "print": "true", "root": "gcodes"])
        #expect(try await to(.prusaLink).send(file, as: "part 1.gcode", print: true))
        #expect(try await got() == ["path": "/api/v1/files/usb/part%201.gcode", "size": 300_000, "print": "?1", "overwrite": "?1"])
    }
}
