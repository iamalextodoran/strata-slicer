import Darwin
import Foundation

/// Runs an engine as its own process, so a crash there can't take the app down. Speaks the protocol in PROTOCOL.md and knows nothing
/// else about the engine.
///
/// The process starts with the first job and stays a while, because engines re-slice faster when they still have the last job.
/// Then it exits to free its memory. Jobs run one after another; use two of these to slice two things at once.
public actor ProcessEngine: SlicingEngine {
    private let executable: URL
    private let arguments: [String]
    private let idleTime: Duration
    private let cancelTime: Duration
    private let startTime: Duration
    private let temporary: URL

    private var running: Running?
    private var known: EngineCapabilities?
    private var busy = false
    private var waiting: [(id: UUID, resume: CheckedContinuation<Bool, Never>)] = []
    private var current: Current?
    private var cancelWaiters: [UUID: [CheckedContinuation<Void, Never>]] = [:]
    private var idleTimer: Task<Void, Never>?
    private let announced = Announced()

    /// - cancelTime: how long a canceled job may take to stop by itself before the process is ended.
    public init(executable: URL, arguments: [String] = [], idleTime: Duration = .seconds(120), cancelTime: Duration = .milliseconds(200), startTime: Duration = .seconds(30),
                temporary: URL = FileManager.default.temporaryDirectory) {
        self.executable = executable; self.arguments = arguments
        self.idleTime = idleTime; self.cancelTime = cancelTime; self.startTime = startTime; self.temporary = temporary
    }

    deinit { running?.quit() }

    /// The engine's process, while there is one.
    public var processIdentifier: pid_t? { running?.process.processIdentifier }

    // MARK: SlicingEngine

    public func capabilities() async throws -> EngineCapabilities {
        if let known { return known }
        let ticket = UUID()
        guard await takeTurn(ticket) else { throw EngineError.canceled }
        defer { endTurn(ticket) }
        _ = try await start()
        return known!
    }

    public func validate(_ job: SliceJob) async throws -> [PrintWarning] {
        try await perform(.validate, job, progress: { _ in }).warnings ?? []
    }

    public nonisolated func slice(_ job: SliceJob) -> AsyncThrowingStream<SliceEvent, Error> {
        announced.add(job.id)
        return AsyncThrowingStream { stream in
            Task {
                defer { announced.remove(job.id) }
                do {
                    let file = temporary.appending(path: Leftovers.name("slice") + ".gcode")
                    let gcode = GCodeFile(temporary: file)      // removes the file again if anything goes wrong
                    let path = SharedMemory.uniqueName()
                    defer { SharedMemory.unlink(path) }
                    let reply = try await perform(.slice, job, gcode: file.path, path: path) { stream.yield(.progress($0)) }
                    stream.yield(.finished(try Self.result(of: reply, gcode: gcode, path: path)))
                    stream.finish()
                } catch { stream.finish(throwing: error) }
            }
            stream.onTermination = { reason in
                if case .cancelled = reason { Task { await self.cancel(job.id) } }
            }
        }
    }

    public func cancel(_ id: SliceJob.ID) async {
        if let i = waiting.firstIndex(where: { $0.id == id }) { waiting.remove(at: i).resume.resume(returning: false); return }
        guard let job = current, job.id == id else { announced.cancel(id); return }
        if !job.canceled {
            current?.canceled = true
            running?.send(Wire.Request(type: .cancel, id: id))
            let process = running, limit = cancelTime
            Task {
                try? await Task.sleep(for: limit)
                if self.current?.ticket == job.ticket { process?.kill() }
            }
        }
        await withCheckedContinuation { cancelWaiters[job.ticket, default: []].append($0) }
    }

    /// Ends the process and frees its memory. The next job starts a new one. Call this before the program exits.
    public func stop() async {
        let process = quit()
        await process?.finished()
    }

    @discardableResult private func quit() -> Running? {
        idleTimer?.cancel()
        defer { running = nil }
        running?.quit()
        return running
    }

    // MARK: Jobs

    private struct Current {
        let ticket = UUID()
        let id: UUID
        var canceled = false
        let progress: @Sendable (SliceProgress) -> Void
        var fraction = 0.0
        var finish: CheckedContinuation<Wire.Reply, Error>?
        /// Set when the answer arrives before anyone waits for it.
        var early: Result<Wire.Reply, Error>?
    }

    private func perform(_ kind: Wire.Request.Kind, _ job: SliceJob, gcode: String = "", path: String = "",
                         progress: @escaping @Sendable (SliceProgress) -> Void) async throws -> Wire.Reply {
        let problems = job.problems
        if !problems.isEmpty { throw EngineError.invalidJob(problems) }
        if announced.isCanceled(job.id) { throw EngineError.canceled }
        guard await takeTurn(job.id) else { throw EngineError.canceled }
        let mine = Current(id: job.id, progress: progress)
        current = mine
        var blocks: [SharedMemory] = []
        defer {
            blocks.forEach { SharedMemory.unlink($0.name) }
            current = nil
            cancelWaiters.removeValue(forKey: mine.ticket)?.forEach { $0.resume() }
            endTurn(job.id)
        }

        let process: Running
        do { process = try await start() } catch { throw current?.canceled == true ? EngineError.canceled : error }
        let wire: Wire.Job
        (wire, blocks) = try Wire.pack(job, gcode: gcode, path: path)
        if current?.canceled == true { throw EngineError.canceled }
        process.send(Wire.Request(type: kind, job: wire))
        return try await withCheckedThrowingContinuation { continuation in
            if let early = current?.early { continuation.resume(with: early) } else { current?.finish = continuation }
        }
    }

    private func finish(_ result: Result<Wire.Reply, Error>) {
        guard let job = current else { return }
        // Whatever the engine said last, a job that was canceled ends as canceled.
        let result = job.canceled ? .failure(EngineError.canceled) : result
        if let waiter = job.finish { current?.finish = nil; waiter.resume(with: result) } else if job.early == nil { current?.early = result }
    }

    private static func result(of reply: Wire.Reply, gcode: GCodeFile, path: String) throws -> SliceResult {
        let count = reply.points ?? 0, layers = reply.layers ?? []
        guard count > 0, layers.allSatisfy({ $0.firstPoint >= 0 && $0.pointCount >= 0 && $0.firstPoint + $0.pointCount <= count }),
              FileManager.default.fileExists(atPath: gcode.url.path) else { throw EngineError.failed("The engine said it was done, but its result is incomplete.") }
        let memory = try SharedMemory.open(name: path, byteCount: count * MemoryLayout<PathPoint>.stride)
        return SliceResult(gcode: gcode, path: ToolPath(memory: memory, count: count), layers: layers, warnings: reply.warnings ?? [],
                           printTime: reply.printTime ?? 0, filamentLength: reply.filamentLength ?? 0, filamentLengths: reply.filamentLengths ?? [])
    }

    // MARK: Turns

    private func takeTurn(_ id: UUID) async -> Bool {
        idleTimer?.cancel()
        if !busy { busy = true; return true }
        return await withCheckedContinuation { waiting.append((id, $0)) }
    }

    private func endTurn(_ id: UUID) {
        if !waiting.isEmpty { waiting.removeFirst().resume.resume(returning: true); return }
        busy = false
        guard running != nil else { return }
        let idle = idleTime
        idleTimer = Task { [weak self] in
            try? await Task.sleep(for: idle)
            if !Task.isCancelled { await self?.stopIfIdle() }
        }
    }

    private func stopIfIdle() { if !busy { quit() } }

    // MARK: Process

    private func start() async throws -> Running {
        if let running, running.alive { return running }
        let process = try Running(executable: executable, arguments: arguments, temporary: temporary)
        running = process
        let limit = startTime
        let watchdog = Task { try? await Task.sleep(for: limit); if !Task.isCancelled { process.kill() } }
        defer { watchdog.cancel() }

        guard let hello = await process.firstReply() else {
            let why = await process.reasonItEnded()
            if running === process { running = nil }
            throw EngineError.failed("The slicing engine didn't start (\(why)).")
        }
        guard hello.type == .ready, hello.protocol == Wire.version, let capabilities = hello.capabilities else {
            process.kill()
            running = nil
            throw EngineError.failed("This slicing engine doesn't fit this version of Strata.")
        }
        known = capabilities
        // Weak, so that letting go of the engine also ends its process.
        Task { [weak self] in
            while let reply = await process.nextReply() { await self?.handle(reply, from: process) }
            await self?.ended(process, why: await process.reasonItEnded())
        }
        return process
    }

    private func ended(_ process: Running, why: String) {
        guard running === process else { return }
        running = nil
        finish(.failure(EngineError.crashed(why)))
    }

    private func handle(_ reply: Wire.Reply, from process: Running) {
        guard running === process, let job = current, reply.id == job.id else { return }
        switch reply.type {
        case .ready: break
        case .progress:
            guard !job.canceled, let stage = reply.stage, let fraction = reply.fraction else { return }
            let next = max(job.fraction, min(1, fraction))
            current?.fraction = next
            job.progress(SliceProgress(stage: stage, fraction: next))
        case .done, .validated: finish(.success(reply))
        case .stopped:
            let message = reply.message ?? "The engine gave no reason."
            switch reply.reason ?? .failed {
            case .canceled: finish(.failure(EngineError.canceled))
            case .refused: finish(.failure(EngineError.refused(message)))
            case .failed: finish(.failure(EngineError.failed(message)))
            }
        }
    }
}

/// Jobs that were handed over but haven't reached the actor yet, so a cancel that gets there first isn't lost.
private final class Announced: @unchecked Sendable {
    private let lock = NSLock()
    private var jobs: [UUID: Bool] = [:]
    func add(_ id: UUID) { lock.withLock { jobs[id] = false } }
    func remove(_ id: UUID) { _ = lock.withLock { jobs.removeValue(forKey: id) } }
    func cancel(_ id: UUID) { lock.withLock { if jobs[id] != nil { jobs[id] = true } } }
    func isCanceled(_ id: UUID) -> Bool { lock.withLock { jobs[id] == true } }
}

/// Temporary files carry the number of the process that made them. If that one was killed before it could clean up, the next one does.
enum Leftovers {
    static func name(_ kind: String) -> String { "strata-\(kind)-\(getpid())-\(UUID().uuidString)" }

    static func sweep(_ folder: URL) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
            guard let pid = name.wholeMatch(of: /strata-(?:engine|slice)-(\d+)-[0-9A-F-]{36}(?:\.gcode)?/).flatMap({ pid_t($0.output.1) }) else { continue }
            if kill(pid, 0) != 0 && errno == ESRCH { try? FileManager.default.removeItem(at: folder.appending(path: name)) }
        }
    }
}

/// One run of the engine's program.
private final class Running: @unchecked Sendable {
    let process = Process()
    private let input = Pipe()
    private let folder: URL
    private let log: URL
    private let replies: AsyncStream<Wire.Reply>
    private var iterator: AsyncStream<Wire.Reply>.AsyncIterator      // used by one task at a time: first `start`, then `listen`
    private let ended: Task<Void, Never>
    private let writer = DispatchQueue(label: "strata.engine.write")
    private let lock = NSLock()
    private var quitting = false

    var alive: Bool { process.isRunning && !lock.withLock { quitting } }

    init(executable: URL, arguments: [String], temporary: URL) throws {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { throw EngineError.failed("The slicing engine is missing (\(executable.path)).") }
        Leftovers.sweep(temporary)
        folder = temporary.appending(path: Leftovers.name("engine"))
        log = folder.appending(path: "log.txt")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: log.path, contents: nil)

        let output = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(["TMPDIR": folder.path + "/"]) { $1 }
        process.currentDirectoryURL = folder
        process.standardInput = input
        process.standardOutput = output
        process.standardError = try FileHandle(forWritingTo: log)
        process.qualityOfService = .userInitiated
        let (exits, exited) = AsyncStream.makeStream(of: Void.self)
        process.terminationHandler = { _ in exited.finish() }
        ended = Task { for await _ in exits {} }
        // Writing to an engine that just died must give an error, not end the app.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        let (stream, feed) = AsyncStream.makeStream(of: Wire.Reply.self)
        replies = stream
        iterator = stream.makeAsyncIterator()
        do { try process.run() } catch {
            exited.finish(); feed.finish()
            try? FileManager.default.removeItem(at: folder)
            throw EngineError.failed("The slicing engine didn't start (\(error.localizedDescription)).")
        }
        let pid = process.processIdentifier
        Thread.detachNewThread { [output] in
            Self.read(output.fileHandleForReading) { line in
                if let reply = try? JSONDecoder().decode(Wire.Reply.self, from: line) { feed.yield(reply); return true }
                Darwin.kill(pid, SIGKILL)         // it's talking nonsense, so nothing it says later can be trusted
                return false
            }
            feed.finish()
        }
    }

    deinit { removeFolder() }
    private func removeFolder() { try? FileManager.default.removeItem(at: folder) }

    /// Waits until the process is gone, and cleans up after it.
    func finished() async { await ended.value; removeFolder() }

    private static func read(_ handle: FileHandle, line: (Data) -> Bool) {
        var rest = Data()
        var chunk = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            let n = Darwin.read(handle.fileDescriptor, &chunk, chunk.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return }
            rest.append(contentsOf: chunk[0..<n])
            while let end = rest.firstIndex(of: 0x0A) {
                let one = rest[rest.startIndex..<end]
                if !one.isEmpty && !line(Data(one)) { return }
                rest.removeSubrange(rest.startIndex...end)
            }
        }
    }

    func firstReply() async -> Wire.Reply? { await nextReply() }
    func nextReply() async -> Wire.Reply? { await iterator.next(isolation: nil) }

    func send(_ request: Wire.Request) {
        guard var data = try? JSONEncoder().encode(request) else { return }
        data.append(0x0A)
        let message = data
        writer.async { [input] in
            message.withUnsafeBytes { bytes in
                var sent = 0
                while sent < bytes.count {
                    let n = Darwin.write(input.fileHandleForWriting.fileDescriptor, bytes.baseAddress! + sent, bytes.count - sent)
                    if n < 0 && errno == EINTR { continue }
                    if n <= 0 { return }      // it's gone; the reader notices and reports it
                    sent += n
                }
            }
        }
    }

    /// Closing stdin tells the engine to exit.
    func quit() {
        lock.withLock { quitting = true }
        writer.async { [input] in try? input.fileHandleForWriting.close() }
    }

    func kill() { if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) } }

    func reasonItEnded() async -> String {
        await ended.value
        let how = process.terminationReason == .uncaughtSignal ? "signal \(process.terminationStatus)" : "code \(process.terminationStatus)"
        let last = (try? String(contentsOf: log, encoding: .utf8))?.split(separator: "\n").last.map { ": " + $0.prefix(200) } ?? ""
        return how + last
    }
}
