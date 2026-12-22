import DiskArbitration
import Foundation

/// An SD card or USB stick in this Mac, which a print can be saved to and carried to the printer.
public struct MemoryCard: Sendable, Equatable, Identifiable {
    public var name: String
    public var folder: URL
    /// In bytes, if macOS says.
    public var free: Int64?
    public var id: String { folder.path }
    public init(name: String, folder: URL, free: Int64? = nil) { self.name = name; self.folder = folder; self.free = free }

    /// The ones that are in now, by name. Backup disks and disk images aren't cards; tests do use disk images.
    public static func all(images: Bool = Home.isTest) -> [MemoryCard] {
        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeIsRemovableKey, .volumeIsReadOnlyKey, .volumeIsLocalKey, .volumeAvailableCapacityKey]
        return (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys), options: .skipHiddenVolumes) ?? []).compactMap { u in
            guard let v = try? u.resourceValues(forKeys: keys), v.volumeIsRemovable == true, v.volumeIsLocal == true, v.volumeIsReadOnly == false, images || !isImage(u) else { return nil }
            return MemoryCard(name: v.volumeName ?? u.lastPathComponent, folder: u, free: v.volumeAvailableCapacity.map(Int64.init))
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func isImage(_ volume: URL) -> Bool {
        guard let s = DASessionCreate(nil), let d = DADiskCreateFromVolumePath(nil, s, volume as CFURL), let about = DADiskCopyDescription(d) as? [String: Any] else { return false }
        return about[kDADiskDescriptionDeviceProtocolKey as String] as? String == "Virtual Interface" || about[kDADiskDescriptionDeviceModelKey as String] as? String == "Disk Image"
    }

    /// Makes it safe to pull out.
    public func eject() async throws {
        do { try await FileManager.default.unmountVolume(at: folder, options: [.allPartitionsAndEjectDisk, .withoutUI]) }
        catch { throw Refusal("\(name) can't be ejected yet: \(error.localizedDescription)") }
    }
}
