import XCTest
import Foundation
@testable import CSCore

/// 临时播放文件清理的测试。
///
/// 这不是洁癖：播放视频要把密文解密成明文 `.mov` 落到 tmp，
/// 那是**未加密的取证画面**。若只在 `onDisappear` 删，App 被杀、崩溃、
/// 或分页容器预建相邻页都会留下残档。所以需要一道「启动即清」的兜底。
final class TemporaryVideoCleanerTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cleaner-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func makeFile(_ name: String) throws {
        try Data("x".utf8).write(to: directory.appendingPathComponent(name))
    }

    /// 只删自己的临时文件，别的东西一概不动——这是清理函数最容易犯的错。
    func testPurgesOnlyPlaybackFiles() throws {
        try makeFile("play-AAA.mov")
        try makeFile("play-BBB.mov")
        try makeFile("unrelated.txt")

        let removed = TemporaryVideoCleaner.purge(in: directory)

        XCTAssertEqual(removed, 2)
        let left = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        XCTAssertEqual(left, ["unrelated.txt"], "非播放文件必须保留")
    }

    /// 空目录不该报错，也不该返回负数。
    func testEmptyDirectoryIsHarmless() {
        XCTAssertEqual(TemporaryVideoCleaner.purge(in: directory), 0)
    }

    /// 目录不存在时安静返回 0：启动路径不该因为一次清理失败而中断。
    func testMissingDirectoryIsHarmless() {
        let ghost = directory.appendingPathComponent("not-here", isDirectory: true)
        XCTAssertEqual(TemporaryVideoCleaner.purge(in: ghost), 0)
    }
}
