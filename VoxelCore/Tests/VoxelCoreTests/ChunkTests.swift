import XCTest
@testable import VoxelCore

final class ChunkTests: XCTestCase {
    func testIndexIsUniqueWithinChunk() {
        var seen = Set<Int>()
        for z in 0..<Chunk.size {
            for y in 0..<Chunk.size {
                for x in 0..<Chunk.size {
                    let i = Chunk.index(x, y, z)
                    XCTAssertTrue(i >= 0 && i < Chunk.volume)
                    XCTAssertNil(seen.update(with: i), "索引重复: \(i)")
                }
            }
        }
        XCTAssertEqual(seen.count, Chunk.volume)
    }

    func testReadWriteAndSolidCount() {
        var c = Chunk(cx: 1, cy: 2, cz: 3)
        XCTAssertEqual(c.solidCount, 0)
        c.set(3, 4, 5, 2)
        XCTAssertEqual(c.get(3, 4, 5), 2)
        XCTAssertEqual(c.solidCount, 1)
        c.set(3, 4, 5, 0)
        XCTAssertEqual(c.solidCount, 0)
    }

    func testOutOfBoundsIsIgnored() {
        var c = Chunk(cx: 0, cy: 0, cz: 0)
        c.set(-1, 0, 0, 7)
        c.set(0, Chunk.size, 0, 7)
        c.set(0, 0, Chunk.size, 7)
        XCTAssertEqual(c.get(-1, 0, 0), 0)
        XCTAssertEqual(c.solidCount, 0)
    }
}
