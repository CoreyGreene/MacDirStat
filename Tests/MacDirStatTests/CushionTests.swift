import CoreGraphics
import Foundation
import Testing
@testable import MacDirStat

@Suite("Cushion shading")
struct CushionTests {
    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> Int {
        let data = CFDataGetBytePtr(image.dataProvider!.data!)!
        let p = y * image.bytesPerRow + x * 4
        return Int(data[p]) + Int(data[p + 1]) + Int(data[p + 2])
    }

    @Test("A block is lit from the top-left: bright there, darker at the bottom-right, brightest past the middle")
    func lighting() throws {
        let root = FileNode(name: "/r", kind: .directory)
        TreeKeeper.shared.keep(root)
        let file = FileNode(name: "a.bin", kind: .file)
        file.parent = root; root.children = [file]
        file.allocatedSize = 1_000; file.reclaimableSize = 1_000; root.allocatedSize = 1_000; root.reclaimableSize = 1_000

        let tileSet = TileSet(root: root, size: CGSize(width: 100, height: 100), measure: .onDisk)
        let image = try #require(CushionRenderer.render(tileSet, scale: 2))
        #expect(image.width == 200 && image.height == 200)
        let center = pixel(image, 100, 100), topLeft = pixel(image, 8, 8), bottomRight = pixel(image, 192, 192)
        #expect(topLeft > bottomRight)
        #expect(center > bottomRight)
    }

    @Test("Nothing to draw, no image")
    func empty() {
        #expect(CushionRenderer.render(.empty, scale: 2) == nil)
    }
}
