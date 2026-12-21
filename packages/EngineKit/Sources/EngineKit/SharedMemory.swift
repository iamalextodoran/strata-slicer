import CShared
import Darwin

/// A block of memory two processes can both see. Big things (meshes, toolpaths) travel this way instead of being copied.
public final class SharedMemory: @unchecked Sendable {
    public let name: String
    public let byteCount: Int
    public let pointer: UnsafeMutableRawPointer

    public static func uniqueName() -> String { "/strata." + String(UInt64.random(in: .min ... .max), radix: 36) }

    /// Makes a new block. The caller removes the name with `unlink` once the other side has opened it or gone away.
    public static func create(name: String, byteCount: Int) throws -> SharedMemory {
        try SharedMemory(name: name, byteCount: byteCount, file: strata_shm_create(name, max(1, byteCount)))
    }

    public static func open(name: String, byteCount: Int) throws -> SharedMemory {
        let file = strata_shm_open(name)
        var info = stat()
        if file >= 0, fstat(file, &info) != 0 || Int(info.st_size) < byteCount {
            close(file)
            throw EngineError.failed("The engine's result was cut short.")
        }
        return try SharedMemory(name: name, byteCount: byteCount, file: file)
    }

    public static func unlink(_ name: String) { shm_unlink(name) }

    private init(name: String, byteCount: Int, file: Int32) throws {
        guard file >= 0 else { throw EngineError.failed("Couldn't share memory with the engine (\(String(cString: strerror(errno)))).") }
        let mapped = mmap(nil, max(1, byteCount), PROT_READ | PROT_WRITE, MAP_SHARED, file, 0)
        close(file)
        guard let mapped, mapped != MAP_FAILED else { throw EngineError.failed("Couldn't share memory with the engine.") }
        self.name = name
        self.byteCount = byteCount
        pointer = mapped
    }

    deinit { munmap(pointer, max(1, byteCount)) }
}
