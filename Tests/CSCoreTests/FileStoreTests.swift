import Foundation
import XCTest

import CSCore

/// FileStore 的字节存取与路径闸门测试——用临时目录当沙盒根，内容只谈字节，不涉及加密。
final class FileStoreTests: XCTestCase {

    private var sandboxRoot: URL!
    private var store: FileStore!

    override func setUpWithError() throws {
        try super.setUpWithError()
        sandboxRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sandboxRoot, withIntermediateDirectories: true)
        store = FileStore(rootURL: sandboxRoot)
    }

    override func tearDownWithError() throws {
        if let sandboxRoot {
            try? FileManager.default.removeItem(at: sandboxRoot)
        }
        sandboxRoot = nil
        store = nil
        try super.tearDownWithError()
    }

    // MARK: - 写入与读回

    /// 写入再读回必须逐字节一致，且中间目录自动创建。
    func testWriteThenReadRoundTrips() throws {
        let payload = Data("photo-bytes-原始字节".utf8)
        let relPath = "original/2026/06/a.heic"

        try store.write(payload, to: relPath)

        XCTAssertTrue(try store.exists(relativePath: relPath), "写入后文件应存在")
        XCTAssertEqual(try store.read(relPath: relPath), payload, "读回内容应与写入完全一致")
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: sandboxRoot.appendingPathComponent(relPath).path
            ),
            "文件应落在注入的根目录下"
        )
    }

    /// 任意二进制（含 0x00–0xFF 全值）都要原样落盘，不能被文本编码改写。
    func testArbitraryBinaryBytesSurviveRoundTrip() throws {
        let payload = Data((0...255).map { UInt8($0) })
        try store.write(payload, to: "original/binary.bin")

        XCTAssertEqual(try store.read(relPath: "original/binary.bin"), payload)
        let onDisk = try Data(
            contentsOf: sandboxRoot.appendingPathComponent("original/binary.bin")
        )
        XCTAssertEqual(onDisk, payload, "磁盘上的字节应与写入的字节相同")
    }

    /// 空数据也要能往返，且读回是空而不是报错。
    func testEmptyPayloadRoundTrips() throws {
        try store.write(Data(), to: "original/empty.dat")

        XCTAssertTrue(try store.exists(relativePath: "original/empty.dat"))
        XCTAssertEqual(try store.read(relPath: "original/empty.dat"), Data())
    }

    /// 覆盖写后为新内容，且目录内不残留任何 `*.tmp-*` 临时文件。
    func testOverwriteReplacesContentAndLeavesNoTemporaryFile() throws {
        let relPath = "watermarked/b.jpg"
        try store.write(Data("first-version".utf8), to: relPath)

        let updated = Data("second-version-longer".utf8)
        try store.write(updated, to: relPath)

        XCTAssertEqual(try store.read(relPath: relPath), updated, "覆盖后应为新内容")

        let directory = sandboxRoot.appendingPathComponent("watermarked", isDirectory: true)
        let entries = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(entries, ["b.jpg"], "覆盖写后目录内应只有目标文件，实际：\(entries)")
    }

    /// 多次覆盖同一文件后内容稳定为最后一次写入。
    func testRepeatedOverwritesKeepLastWrite() throws {
        let relPath = "original/repeat.dat"
        for index in 0..<5 {
            try store.write(Data("version-\(index)".utf8), to: relPath)
        }
        XCTAssertEqual(try store.read(relPath: relPath), Data("version-4".utf8))
    }

    // MARK: - 路径闸门

    /// 绝对路径必须拒绝，并抛 pathEscapesRoot。
    func testRejectsAbsolutePath() {
        XCTAssertThrowsError(try store.write(Data(), to: "/etc/hosts")) { error in
            XCTAssertEqual(error as? FileStoreError, .pathEscapesRoot("/etc/hosts"))
        }
        XCTAssertThrowsError(try store.read(relPath: "/etc/hosts")) { error in
            XCTAssertEqual(error as? FileStoreError, .pathEscapesRoot("/etc/hosts"))
        }
    }

    /// 含 `..` 段的相对路径必须拒绝，且不在根目录外留下任何文件。
    func testRejectsParentDirectorySegment() throws {
        for relPath in ["../escape.dat", "a/../../escape.dat", "a/../b.dat"] {
            XCTAssertThrowsError(try store.write(Data(), to: relPath), "应拒绝：\(relPath)") { error in
                XCTAssertEqual(error as? FileStoreError, .pathEscapesRoot(relPath))
            }
        }

        let escaped = sandboxRoot.deletingLastPathComponent()
            .appendingPathComponent("escape.dat")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: escaped.path),
            "越界写入不应在根目录外产生文件"
        )
    }

    /// 空路径拒绝为 invalidRelativePath；只有分隔符的路径按绝对路径拒绝为 pathEscapesRoot。
    func testRejectsEmptyPath() {
        XCTAssertThrowsError(try store.write(Data(), to: "")) { error in
            XCTAssertEqual(error as? FileStoreError, .invalidRelativePath(""))
        }
        for relPath in ["/", "//"] {
            XCTAssertThrowsError(try store.write(Data(), to: relPath), "应拒绝：\(relPath)") { error in
                XCTAssertEqual(error as? FileStoreError, .pathEscapesRoot(relPath))
            }
        }
    }

    /// 读取不存在的文件应抛 fileNotFound，而不是返回空数据。
    func testReadMissingFileThrows() {
        XCTAssertThrowsError(try store.read(relPath: "original/missing.heic")) { error in
            XCTAssertEqual(error as? FileStoreError, .fileNotFound("original/missing.heic"))
        }
    }

    // MARK: - 根目录注入与别名

    /// 两个根目录互不串味：写进 A 的文件在 B 里看不到。
    func testRootIsolation() throws {
        let otherRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileStoreTests-other-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: otherRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: otherRoot) }

        let otherStore = FileStore(rootURL: otherRoot)
        try store.write(Data("in-A".utf8), to: "original/a.dat")

        XCTAssertFalse(try otherStore.exists(relativePath: "original/a.dat"), "另一根目录不应看到该文件")
        XCTAssertThrowsError(try otherStore.read(relPath: "original/a.dat"))
    }

    /// 主接口与兼容别名读写的是同一份字节。
    func testCompatibilityAliasesShareStorage() throws {
        let legacyStore = FileStore(root: sandboxRoot)

        try legacyStore.save(Data("via-save".utf8), relativePath: "original/alias.dat")
        XCTAssertEqual(try store.read(relPath: "original/alias.dat"), Data("via-save".utf8))

        try store.write(Data("via-write".utf8), to: "original/alias.dat")
        XCTAssertEqual(try legacyStore.load(relativePath: "original/alias.dat"), Data("via-write".utf8))
    }

    /// 删除后 exists 为 false，重复删除不报错。
    func testDeleteIsIdempotent() throws {
        try store.write(Data("temp".utf8), to: "original/gone.dat")
        try store.delete(relativePath: "original/gone.dat")
        XCTAssertFalse(try store.exists(relativePath: "original/gone.dat"))

        XCTAssertNoThrow(try store.delete(relativePath: "original/gone.dat"))
    }
}
