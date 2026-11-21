import Darwin
import Foundation

/// One APFS volume's share of the disk, as `diskutil apfs list` reports it.
struct VolumeUsage: Identifiable, Equatable {
    let device: String // e.g. disk3s5
    let name: String
    let roles: [String] // System, Data, Preboot, Recovery, VM, Update…
    let bytesInUse: Int64
    var id: String { device }
}

/// The APFS container holding the startup disk: total size, free space, and each volume's usage.
/// All volumes in a container share its free space.
struct ContainerUsage: Equatable {
    let reference: String // e.g. disk3
    let capacity: Int64
    let free: Int64
    let volumes: [VolumeUsage]

    var used: Int64 { capacity - free }
    var usedByVolumes: Int64 { volumes.reduce(0) { $0 + $1.bytesInUse } }
    /// Space the container uses for itself (metadata, space managers), not charged to any volume.
    var overhead: Int64 { max(0, used - usedByVolumes) }

    func volume(role: String) -> VolumeUsage? { volumes.first { $0.roles.contains(role) } }
}

/// Everything the disk bar needs, gathered without scanning any files.
struct DiskSummary: Equatable {
    let container: ContainerUsage
    /// Used space macOS can free automatically when needed (caches, snapshots it manages).
    let purgeable: Int64?
    /// Local APFS snapshots of the startup disk: macOS update snapshots and Time Machine ones.
    let snapshotNames: [String]
}

enum DiskLayout {
    static let dataVolumePath = "/System/Volumes/Data"

    /// Finds the container that holds `volumeDevice` (e.g. "disk3s5") in `diskutil apfs list -plist` output.
    static func parse(apfsList: Data, containingVolume volumeDevice: String) -> ContainerUsage? {
        guard let root = try? PropertyListSerialization.propertyList(from: apfsList, format: nil) as? [String: Any],
              let containers = root["Containers"] as? [[String: Any]] else { return nil }
        for container in containers {
            let volumes = (container["Volumes"] as? [[String: Any]] ?? []).compactMap { volume -> VolumeUsage? in
                guard let device = volume["DeviceIdentifier"] as? String else { return nil }
                return VolumeUsage(device: device,
                                   name: volume["Name"] as? String ?? device,
                                   roles: volume["Roles"] as? [String] ?? [],
                                   bytesInUse: (volume["CapacityInUse"] as? NSNumber)?.int64Value ?? 0)
            }
            guard volumes.contains(where: { $0.device == volumeDevice }) else { continue }
            return ContainerUsage(reference: container["ContainerReference"] as? String ?? "",
                                  capacity: (container["CapacityCeiling"] as? NSNumber)?.int64Value ?? 0,
                                  free: (container["CapacityFree"] as? NSNumber)?.int64Value ?? 0,
                                  volumes: volumes)
        }
        return nil
    }

    /// The device a path's volume is mounted from, e.g. "disk3s5".
    static func device(for path: String) -> String? {
        var info = statfs()
        guard statfs(path, &info) == 0 else { return nil }
        let from = withUnsafeBytes(of: &info.f_mntfromname) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        return from.hasPrefix("/dev/") ? String(from.dropFirst(5)) : from
    }

    /// Runs `diskutil`, `tmutil` and a volume capacity query. Takes a fraction of a second.
    static func load() -> DiskSummary? {
        guard let dataDevice = device(for: dataVolumePath),
              let plist = run("/usr/sbin/diskutil", ["apfs", "list", "-plist"]),
              let container = parse(apfsList: plist, containingVolume: dataDevice) else { return nil }

        var purgeable: Int64?
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
        if let values = try? URL(fileURLWithPath: dataVolumePath).resourceValues(forKeys: keys),
           let important = values.volumeAvailableCapacityForImportantUsage,
           let available = values.volumeAvailableCapacity {
            purgeable = max(0, important - Int64(available))
        }

        let snapshots = run("/usr/bin/tmutil", ["listlocalsnapshots", "/"])
            .map { String(decoding: $0, as: UTF8.self) }?
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("com.apple.") } ?? []

        return DiskSummary(container: container, purgeable: purgeable, snapshotNames: snapshots)
    }

    private static func run(_ tool: String, _ arguments: [String]) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? data : nil
    }
}

/// One slice of the disk bar.
struct DiskSegment: Identifiable, Equatable {
    enum Kind: String { case scanned, restOfData, system, support, overhead, free }
    let kind: Kind
    let label: String
    let bytes: Int64
    let detail: String
    var id: String { kind.rawValue }
}

enum DiskBarModel {
    /// Splits the container into slices that always add up to its capacity.
    /// - Parameters:
    ///   - scannedBytes: physical size of the current scan (reclaimable: clones counted once), if the
    ///     scan is on the Data volume.
    ///   - scanName: what to call the scanned slice.
    ///   - wholeVolume: true when the scan was the entire Data volume.
    ///   - unreadableFolders: folders the scan couldn't read.
    static func segments(for summary: DiskSummary, scannedBytes: Int64?, scanName: String = "",
                         wholeVolume: Bool = false, unreadableFolders: Int = 0) -> [DiskSegment] {
        let container = summary.container
        var segments: [DiskSegment] = []
        let data = container.volume(role: "Data")
        let dataBytes = data?.bytesInUse ?? 0

        if let scannedBytes, data != nil {
            let scanned = min(scannedBytes, dataBytes)
            segments.append(DiskSegment(
                kind: .scanned, label: wholeVolume ? "Your files" : scanName, bytes: scanned,
                detail: "What this scan found, with APFS clones counted once (the Reclaimable size)."))
            var reasons: [String] = []
            if wholeVolume {
                if unreadableFolders > 0 { reasons.append("\(unreadableFolders.formatted()) folders the scan couldn't read") }
                // macOS update snapshots belong to the system volume; Time Machine ones hold Data volume blocks.
                let timeMachine = summary.snapshotNames.filter { $0.hasPrefix("com.apple.TimeMachine") }.count
                if timeMachine > 0 {
                    reasons.append("\(timeMachine) Time Machine local snapshot\(timeMachine == 1 ? "" : "s") (macOS doesn't report their size)")
                }
                reasons.append("file system metadata")
                reasons.append("blocks shared with edited clones that can't be traced")
            }
            segments.append(DiskSegment(
                kind: .restOfData, label: wholeVolume ? "Not seen by scan" : "Rest of Data volume",
                bytes: dataBytes - scanned,
                detail: wholeVolume
                    ? "Used on the Data volume but not found as files: " + reasons.joined(separator: ", ") + "."
                    : "Everything else on the Data volume (your other files, apps, caches)."))
        } else if let data {
            segments.append(DiskSegment(kind: .restOfData, label: "Data", bytes: data.bytesInUse,
                                        detail: "Your files, apps and settings (the Data volume)."))
        }

        if let system = container.volume(role: "System") {
            segments.append(DiskSegment(kind: .system, label: "macOS", bytes: system.bytesInUse,
                                        detail: "The sealed, read-only system volume. Can't be changed or cleaned."))
        }

        let support = container.volumes.filter { !$0.roles.contains("Data") && !$0.roles.contains("System") }
        if !support.isEmpty {
            let parts = support.sorted { $0.bytesInUse > $1.bytesInUse }
                .map { "\($0.roles.first ?? $0.name) \(formatBytes($0.bytesInUse))" }
            segments.append(DiskSegment(
                kind: .support, label: "System support", bytes: support.reduce(0) { $0 + $1.bytesInUse },
                detail: "Other macOS volumes: " + parts.joined(separator: ", ")
                    + ". VM is swap; Preboot holds boot files and downloadable system components."))
        }

        if container.overhead > 0 {
            segments.append(DiskSegment(kind: .overhead, label: "APFS overhead", bytes: container.overhead,
                                        detail: "Space the container uses for its own bookkeeping."))
        }

        var freeDetail = "Free space shared by all volumes."
        if let purgeable = summary.purgeable, purgeable > 0 {
            freeDetail += " macOS can also free about \(formatBytes(purgeable)) of purgeable space when it needs room."
        }
        segments.append(DiskSegment(kind: .free, label: "Free", bytes: container.free, detail: freeDetail))
        return segments
    }
}
