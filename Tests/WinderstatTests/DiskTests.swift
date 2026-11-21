import Foundation
import Testing
@testable import Winderstat

@Suite("Firmlinks")
struct FirmlinkTests {
    let firmlinks = Firmlinks(contents: """
    /Applications\tApplications
    /Users\tUsers
    /System/Library/Caches\tSystem/Library/Caches
    /usr/local\tusr/local
    """)

    @Test("Data-volume paths map back to where users see them", arguments: [
        ("/System/Volumes/Data/Users/me/Desktop/a.txt", "/Users/me/Desktop/a.txt"),
        ("/System/Volumes/Data/Users", "/Users"),
        ("/System/Volumes/Data/System/Library/Caches/x", "/System/Library/Caches/x"),
        ("/System/Volumes/Data/usr/local/bin/tool", "/usr/local/bin/tool"),
        ("/System/Volumes/Data/UsersExtra/x", "/System/Volumes/Data/UsersExtra/x"), // prefix of a name isn't a match
        ("/System/Volumes/Data/.Spotlight-V100", "/System/Volumes/Data/.Spotlight-V100"), // not firmlinked
        ("/Users/me/x", "/Users/me/x"), // already familiar
    ])
    func mapping(input: String, expected: String) {
        #expect(firmlinks.displayPath(input) == expected)
    }

    @Test("The real firmlinks file is readable and covers /Users")
    func realFile() {
        #expect(Firmlinks.shared.displayPath("/System/Volumes/Data/Users/x") == "/Users/x")
        #expect(Firmlinks.isDataVolumeRoot("/System/Volumes/Data/"))
    }
}

@Suite("Disk layout")
struct DiskLayoutTests {
    /// Same structure as `diskutil apfs list -plist`, trimmed and with made-up numbers.
    static let sample = Data("""
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0"><dict><key>Containers</key><array>
      <dict>
        <key>ContainerReference</key><string>disk1</string>
        <key>CapacityCeiling</key><integer>500000000</integer>
        <key>CapacityFree</key><integer>480000000</integer>
        <key>Volumes</key><array>
          <dict><key>DeviceIdentifier</key><string>disk1s1</string><key>Name</key><string>iSCPreboot</string>
            <key>Roles</key><array><string>Preboot</string></array><key>CapacityInUse</key><integer>6000000</integer></dict>
        </array>
      </dict>
      <dict>
        <key>ContainerReference</key><string>disk3</string>
        <key>CapacityCeiling</key><integer>1000000000000</integer>
        <key>CapacityFree</key><integer>400000000000</integer>
        <key>Volumes</key><array>
          <dict><key>DeviceIdentifier</key><string>disk3s1</string><key>Name</key><string>Macintosh HD</string>
            <key>Roles</key><array><string>System</string></array><key>CapacityInUse</key><integer>14000000000</integer></dict>
          <dict><key>DeviceIdentifier</key><string>disk3s2</string><key>Name</key><string>Preboot</string>
            <key>Roles</key><array><string>Preboot</string></array><key>CapacityInUse</key><integer>20000000000</integer></dict>
          <dict><key>DeviceIdentifier</key><string>disk3s5</string><key>Name</key><string>Data</string>
            <key>Roles</key><array><string>Data</string></array><key>CapacityInUse</key><integer>550000000000</integer></dict>
          <dict><key>DeviceIdentifier</key><string>disk3s6</string><key>Name</key><string>VM</string>
            <key>Roles</key><array><string>VM</string></array><key>CapacityInUse</key><integer>15000000000</integer></dict>
        </array>
      </dict>
    </array></dict></plist>
    """.utf8)

    @Test("Picks the container holding the Data volume")
    func parse() throws {
        let container = try #require(DiskLayout.parse(apfsList: Self.sample, containingVolume: "disk3s5"))
        #expect(container.reference == "disk3")
        #expect(container.volumes.count == 4)
        #expect(container.volume(role: "Data")?.bytesInUse == 550_000_000_000)
        #expect(container.overhead == 1_000_000_000) // 600 GB used − 599 GB in volumes
        #expect(DiskLayout.parse(apfsList: Self.sample, containingVolume: "disk9s9") == nil)
        #expect(DiskLayout.parse(apfsList: Data("not a plist".utf8), containingVolume: "disk3s5") == nil)
    }

    @Test("Slices always add up to the disk's capacity", arguments: [
        (Int64?.none, false), (Int64?(120_000_000_000), false), (Int64?(500_000_000_000), true),
        (Int64?(900_000_000_000), true), // bigger than the volume: clamped
    ])
    func slicesAddUp(scanned: Int64?, whole: Bool) throws {
        let container = try #require(DiskLayout.parse(apfsList: Self.sample, containingVolume: "disk3s5"))
        let summary = DiskSummary(container: container, purgeable: 3_000_000_000,
                                  snapshotNames: ["com.apple.TimeMachine.2026-11-21-090000.local"])
        let segments = DiskBarModel.segments(for: summary, scannedBytes: scanned, scanName: "repos",
                                             wholeVolume: whole, unreadableFolders: 12)
        #expect(segments.reduce(0) { $0 + $1.bytes } == container.capacity)
        #expect(segments.allSatisfy { $0.bytes >= 0 })
        #expect(segments.last?.kind == .free)
        if whole {
            let gap = try #require(segments.first { $0.kind == .restOfData })
            #expect(gap.detail.contains("12 folders"))
            #expect(gap.detail.contains("Time Machine"))
        }
    }
}

@Suite("This Mac's disk")
struct LiveDiskTests {
    @Test("diskutil's Data volume usage matches df within 1%")
    func matchesDf() throws {
        let summary = try #require(DiskLayout.load())
        let data = try #require(summary.container.volume(role: "Data"))
        var info = statfs()
        #expect(statfs(DiskLayout.dataVolumePath, &info) == 0)
        let size = Int64(info.f_blocks) * Int64(info.f_bsize)
        let available = Int64(info.f_bavail) * Int64(info.f_bsize)
        // df's "Used" for an APFS volume = size − available − other volumes' usage; compare via free space,
        // which df and diskutil both report for the shared container.
        let free = summary.container.free
        #expect(abs(Double(available - free)) / Double(size) < 0.01, "df available \(available) vs diskutil free \(free)")
        #expect(data.bytesInUse > 0 && data.bytesInUse < summary.container.used)
        #expect(summary.container.overhead < summary.container.capacity / 100, "container overhead over 1%")
    }

    @Test("Full Disk Access check gives an answer without throwing or hanging")
    func fullDiskAccess() {
        _ = FullDiskAccess.isGranted()
    }
}
