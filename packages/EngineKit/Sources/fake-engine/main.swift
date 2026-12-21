// The fake engine as a separate program. It speaks the same protocol as the real one, and can misbehave on purpose:
//   --slow MS        each layer takes this long
//   --crash          dies halfway
//   --hang           ignores cancel
//   --garbage        prints something that isn't a message halfway
//   --dead           exits right at the start
//   --old            says it speaks another protocol version
import EngineKit
import FakeEngine
import Foundation

let arguments = CommandLine.arguments
func has(_ flag: String) -> Bool { arguments.contains(flag) }
func reply(_ message: Wire.Reply) {
    var data = try! JSONEncoder().encode(message)
    data.append(0x0A)
    FileHandle.standardOutput.write(data)
}

if has("--dead") { FileHandle.standardError.write(Data("no thanks\n".utf8)); exit(3) }
let slow = arguments.firstIndex(of: "--slow").flatMap { Int(arguments[$0 + 1]) } ?? 0
let engine = FakeEngine(layerTime: .milliseconds(slow))
var hello = Wire.Reply(type: .ready)
hello.protocol = has("--old") ? Wire.version - 1 : Wire.version
hello.capabilities = FakeEngine.capabilities
reply(hello)

func stopped(_ id: UUID, _ error: Error) -> Wire.Reply {
    var out = Wire.Reply(type: .stopped, id: id)
    switch error as? EngineError {
    case .canceled: out.reason = .canceled
    case .refused(let why): out.reason = .refused; out.message = why
    case .invalidJob(let why): out.reason = .refused; out.message = why.joined(separator: "\n")
    default: out.reason = .failed; out.message = error.localizedDescription
    }
    return out
}

func work(_ job: Wire.Job) async -> Wire.Reply {
    do {
        let result = try await engine.result(of: Wire.unpack(job)) { p in
            if p.fraction >= 0.5 {
                if has("--crash") { FileHandle.standardError.write(Data("ouch\n".utf8)); abort() }
                if has("--garbage") { print("this is not a message"); fflush(stdout) }
            }
            var message = Wire.Reply(type: .progress, id: job.id)
            message.stage = p.stage; message.fraction = p.fraction
            reply(message)
        }
        try result.gcode.save(to: URL(filePath: job.gcode))
        let bytes = result.path.count * MemoryLayout<PathPoint>.stride
        let memory = try SharedMemory.create(name: job.path, byteCount: bytes)
        memory.pointer.copyMemory(from: result.path.memory.pointer, byteCount: bytes)
        var done = Wire.Reply(type: .done, id: job.id)
        done.points = result.path.count; done.layers = result.layers; done.warnings = result.warnings
        done.printTime = result.printTime; done.filamentLength = result.filamentLength; done.filamentLengths = result.filamentLengths.isEmpty ? nil : result.filamentLengths
        return done
    } catch { return stopped(job.id, error) }
}

while let line = readLine() {
    let request = try JSONDecoder().decode(Wire.Request.self, from: Data(line.utf8))
    switch request.type {
    case .cancel: if !has("--hang") { Task.detached { await engine.cancel(request.id!) } }
    case .slice: Task.detached { reply(await work(request.job!)) }
    case .validate:
        Task.detached {
            do {
                var out = Wire.Reply(type: .validated, id: request.job!.id)
                out.warnings = try await engine.validate(Wire.unpack(request.job!))
                reply(out)
            } catch { reply(stopped(request.job!.id, error)) }
        }
    }
}
