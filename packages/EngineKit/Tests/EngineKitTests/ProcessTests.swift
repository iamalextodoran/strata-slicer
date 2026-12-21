@testable import EngineKit
import FakeEngine
import Foundation
import Testing

/// Engines that die, hang or talk nonsense must never hurt the app.
@Suite("Engine process", .serialized)
struct ProcessTests {
    static func exists(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }
    static func eventually(_ what: String, _ check: () async -> Bool) async {
        for _ in 0..<200 { if await check() { return }; try? await Task.sleep(for: .milliseconds(20)) }
        Issue.record("never happened: \(what)")
    }
    func fake(_ arguments: String..., idle: Duration = .seconds(60)) -> ProcessEngine { ProcessEngine(executable: fakeProgram, arguments: arguments, idleTime: idle) }

    @Test("A crash is reported, and slicing again works")
    func crash() async throws {
        let engine = fake("--crash")
        for _ in 0..<2 {
            do { _ = try await engine.result(of: job()); Issue.record("should have crashed") } catch let EngineError.crashed(why) {
                #expect(why.contains("signal 6") && why.contains("ouch"), "\(why)")
            }
        }
    }

    @Test("Killing an engine in the middle of a slice does no harm", arguments: TestEngine.all.filter { $0 != .fake })
    func killed(_ which: TestEngine) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "killed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = which == .real ? ProcessEngine(executable: realEngine, temporary: folder) : ProcessEngine(executable: fakeProgram, arguments: ["--slow", "3"], temporary: folder)
        let expected = try await which.make().result(of: job()).comparable
        var killed = false
        do {
            for try await event in engine.slice(bigJob()) {
                if case .progress(let p) = event, p.fraction > 0.1, !killed { killed = true; kill(try #require(await engine.processIdentifier), SIGKILL) }
            }
            Issue.record("finished although it was killed")
        } catch let EngineError.crashed(why) { #expect(why.contains("signal 9")) }
        #expect(try await engine.result(of: job()).comparable == expected)
        await engine.stop()
        await Self.eventually("temporary files are gone") { (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) == [] }
    }

    @Test("An engine that ignores cancel is ended")
    func hang() async throws {
        let engine = fake("--slow", "20", "--hang"), big = bigJob(), stream = engine.slice(big)
        // The first progress says the engine has the job. A cancel that comes sooner ends the job before the engine gets it,
        // and an engine that never got it is fine and stays for the next job.
        var events = stream.makeAsyncIterator()
        _ = try await events.next()
        let pid = try #require(await engine.processIdentifier), t = ContinuousClock.now
        await engine.cancel(big.id)
        #expect(ContinuousClock.now - t < .milliseconds(600))
        await #expect(throws: EngineError.canceled) { while try await events.next() != nil {} }
        await Self.eventually("process is gone") { !Self.exists(pid) }
    }

    @Test("An engine that talks nonsense is ended")
    func garbage() async throws {
        await #expect(throws: EngineError.self) { try await fake("--garbage").result(of: job()) }
    }

    @Test("Says why an engine doesn't start")
    func dead() async throws {
        do { _ = try await fake("--dead").capabilities(); Issue.record("should fail") } catch { #expect(error.localizedDescription.contains("no thanks"), "\(error)") }
        do { _ = try await fake("--old").capabilities(); Issue.record("should fail") } catch { #expect(error.localizedDescription.contains("version of Strata"), "\(error)") }
        let missing = ProcessEngine(executable: URL(filePath: "/nowhere/engine"))
        do { _ = try await missing.result(of: job()); Issue.record("should fail") } catch { #expect(error.localizedDescription.contains("missing"), "\(error)") }
    }

    @Test("Exits after a while to free its memory, and starts again when needed")
    func idle() async throws {
        let engine = fake(idle: .milliseconds(150))
        _ = try await engine.result(of: job())
        let pid = try #require(await engine.processIdentifier)
        #expect(Self.exists(pid))
        await Self.eventually("process is gone") { !Self.exists(pid) }
        _ = try await engine.result(of: job())
        #expect(await engine.processIdentifier != pid)
    }

    @Test("Goes away when nobody uses it anymore")
    func released() async throws {
        var engine: ProcessEngine? = fake()
        _ = try await engine!.capabilities()
        let pid = try #require(await engine!.processIdentifier)
        engine = nil
        await Self.eventually("process is gone") { !Self.exists(pid) }
    }

    @Test("Survives an engine that died while idle")
    func diedIdle() async throws {
        let engine = fake()
        _ = try await engine.result(of: job())
        let pid = try #require(await engine.processIdentifier)
        kill(pid, SIGKILL)
        await Self.eventually("process is gone") { await engine.processIdentifier == nil }
        #expect(try await engine.result(of: job()).layers.count == 50)
    }

    @Test("Cleans up after a program that was killed, and nothing else")
    func sweeps() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sweep-\(UUID().uuidString)"), id = UUID().uuidString
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let gone = 99_999_999      // higher than any process number
        let old = ["strata-engine-\(gone)-\(id)", "strata-slice-\(gone)-\(id).gcode"]
        let keep = [Leftovers.name("engine"), "strata-engine-\(gone)", "strata-notes-\(gone)-\(id)", "strata-slice-\(gone)-\(id).gcode.bak", "my strata-slice-\(gone)-\(id).gcode"]
        for name in old + keep { try Data().write(to: folder.appending(path: name)) }
        Leftovers.sweep(folder)
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: folder.path)) == Set(keep))
    }

    @Test("Leaves no G-code behind once the result is let go")
    func cleansUp() async throws {
        let engine = fake(), saved = FileManager.default.temporaryDirectory.appending(path: "kept-\(UUID().uuidString).gcode")
        defer { try? FileManager.default.removeItem(at: saved) }
        var result: SliceResult? = try await engine.result(of: job())
        let file = result!.gcode.url
        try result!.gcode.save(to: saved)
        #expect(FileManager.default.fileExists(atPath: file.path))
        result = nil
        #expect(!FileManager.default.fileExists(atPath: file.path) && FileManager.default.fileExists(atPath: saved.path))
    }
}

@Suite("Settings")
struct SettingTests {
    @Test("Every standard value is allowed")
    func standards() { for s in Setting.all { #expect(s.problem(with: s.standard) == nil, "\(s.id)") } }

    @Test("Points are 24 bytes, laid out as the preview expects")
    func layout() {
        #expect(MemoryLayout<PathPoint>.stride == 24)
        #expect([MemoryLayout<PathPoint>.offset(of: \.width), MemoryLayout<PathPoint>.offset(of: \.feature), MemoryLayout<PathPoint>.offset(of: \.speed), MemoryLayout<PathPoint>.offset(of: \.flow)] == [12, 16, 20, 22])
    }

    @Test("Reads typed values")
    func parsing() {
        #expect(Setting.byID["infill"]!.parse("15%") == .number(15))
        #expect(Setting.byID["supports"]!.parse("ON") == .toggle(true))
        #expect(Setting.byID["infillPattern"]!.parse("Gyroid") == .choice("gyroid"))
        #expect(Setting.byID["layerHeight"]!.parse("thin") == nil && Setting.byID["layerHeight"]!.parse("nan") == nil)
    }

    @Test("Numbers and switches don't get mixed up in JSON")
    func json() throws {
        let s = PrintSettings(["walls": .number(1), "supports": .toggle(true), "seam": .choice("back")])
        #expect(try JSONDecoder().decode(PrintSettings.self, from: JSONEncoder().encode(s)) == s)
    }
}
