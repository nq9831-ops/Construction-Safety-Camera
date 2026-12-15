import XCTest
@testable import CSCore

/// `ZipWriter` 的结构与正确性测试。
///
/// 结构断言按 PKWARE APPNOTE 逐字段核对；CRC 用公开已知向量。
/// 最后一条用系统 `unzip` 做「外部独立通道」验证——不是我们写的解析器
/// 自己证明自己。
final class ZipWriterTests: XCTestCase {

    func testCRC32KnownVectors() {
        // 空数据 CRC-32 = 0。
        XCTAssertEqual(ZipWriter.crc32(Data()), 0)
        // 公开标准向量："123456789" → 0xCBF43926。
        let vector = "123456789".data(using: .utf8)!
        XCTAssertEqual(ZipWriter.crc32(vector), 0xCBF4_3926)
    }

    func testZipHasEOCDAndStoreMethod() throws {
        let data = ZipWriter.zip(entries: [
            ("a.jpg", Data(repeating: 0xAB, count: 10)),
            ("b/c.jpg", "hello".data(using: .utf8)!),
        ])
        // EOCD 魔数在尾部 22 字节处（无注释）。
        let eocdMagic = Data([0x50, 0x4b, 0x05, 0x06])
        XCTAssertEqual(data.suffix(22).prefix(4), eocdMagic)

        // local header 魔数。
        XCTAssertEqual(data.prefix(4), Data([0x50, 0x4b, 0x03, 0x04]))

        // 第一条目的 method 字段 = 0（store）。local header 布局：
        // 0..4 magic, 4..6 version, 6..8 flags, 8..10 method。
        let method = data[8] | (data[9] << 8)
        XCTAssertEqual(method, 0)

        // 文件名字节原样出现在 local header 之后。
        let nameStart = 30
        let nameEnd = nameStart + "a.jpg".utf8.count
        XCTAssertEqual(data[nameStart..<nameEnd], "a.jpg".data(using: .utf8)!)
    }

    func testZipEOCDCountsMatchEntries() throws {
        let entries = 3
        let data = ZipWriter.zip(entries: (0..<entries).map {
            ("file\($0).jpg", Data(repeating: UInt8($0), count: 8))
        })
        // EOCD：magic(4) + disk(2) + cdDisk(2) + count(2) + count(2)。
        let eocdStart = data.count - 22
        let countInEOCD = Int(data[eocdStart + 10]) | (Int(data[eocdStart + 11]) << 8)
        XCTAssertEqual(countInEOCD, entries)

        // central directory 里每条的 method 也是 0（store）。
        // 找 central 魔数 PK\x01\x02 出现次数 == 条目数。
        let cdMagic = Data([0x50, 0x4b, 0x01, 0x02])
        var occurrences = 0
        var range = data.startIndex..<data.endIndex
        while let found = data.range(of: cdMagic, options: [], in: range) {
            occurrences += 1
            range = (found.lowerBound + 4)..<data.endIndex
        }
        XCTAssertEqual(occurrences, entries)
    }

    func testZipRoundTripsThroughSystemUnzip() throws {
        // 外部独立通道：让系统 unzip 检查结构，而不是用我们自己的解析。
        guard FileManager.default.fileExists(atPath: "/usr/bin/unzip") else {
            throw XCTSkip("无 /usr/bin/unzip 的环境跳过")
        }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zipw-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let payload = "测试内容 test content".data(using: .utf8)!
        let zipData = ZipWriter.zip(entries: [("记录 1.txt", payload)])
        let zipURL = dir.appendingPathComponent("out.zip")
        try zipData.write(to: zipURL)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-t", zipURL.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "unzip -t 必须通过")
    }
}
