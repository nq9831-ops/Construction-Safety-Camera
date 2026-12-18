import CoreGraphics
import SwiftData
import XCTest
@testable import CSCore

/// 备份包全链路（不同主密钥的恢复）：
/// 源设备（密钥 Ks）组包 → 新设备（密钥 Kt）按密码解封、校验、重加密、合并，
/// 恢复完成后整库只有一把 Kt，且本机密钥能解开恢复出的文件。
///
/// 这里复用 App 层编排器使用的同一组内核构件
/// （清单解码 → 密码解封 → 哈希校验 → `RestoreFileResolver` 决策 → 按 id 合并），
/// 只是文件传输环节换成直接读写临时目录——与 FilesFolderProvider 的行为等价。
final class BackupRestoreFlowTests: XCTestCase {

    private var sourceSandbox: URL!
    private var targetSandbox: URL!
    private var packageRoot: URL!
    private var sourceContainer: ModelContainer!
    private var targetContainer: ModelContainer!

    /// 源设备主密钥（Ks）。
    private var sourceKey: Data!
    private var sourceCrypto: FileCrypto!
    private var sourceStore: FileStore!
    /// 目标设备主密钥（Kt），与 Ks 不同。
    private var targetKey: Data!
    private var targetCrypto: FileCrypto!
    private var targetStore: FileStore!

    private let password = "新手机恢复密码"
    /// 恢复的「明文照片字节」。
    private let photoPlain = Data("取证照片原始字节-2026".utf8)

    override func setUpWithError() throws {
        try super.setUpWithError()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("BackupRestoreFlow-\(UUID().uuidString)", isDirectory: true)
        sourceSandbox = root.appendingPathComponent("source-sandbox")
        targetSandbox = root.appendingPathComponent("target-sandbox")
        packageRoot = root.appendingPathComponent("package")
        for url in [sourceSandbox!, targetSandbox!, packageRoot!] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }

        sourceKey = FileCrypto.generateKeyData()
        sourceCrypto = try FileCrypto(keyData: sourceKey)
        sourceStore = FileStore(rootURL: sourceSandbox)
        targetKey = FileCrypto.generateKeyData()
        targetCrypto = try FileCrypto(keyData: targetKey)
        targetStore = FileStore(rootURL: targetSandbox)
        XCTAssertNotEqual(sourceKey, targetKey, "夹具要求两台设备密钥不同")

        sourceContainer = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        targetContainer = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
    }

    override func tearDownWithError() throws {
        if let root = packageRoot?.deletingLastPathComponent() {
            try? FileManager.default.removeItem(at: root)
        }
        sourceSandbox = nil
        targetSandbox = nil
        packageRoot = nil
        sourceContainer = nil
        targetContainer = nil
        try super.tearDownWithError()
    }

    // MARK: 源设备组包（与备份编排器同构）

    /// 在源设备上建一条记录 + 加密文件，把备份包写入 packageRoot。
    private func makeBackupPackage() throws -> BackupManifest {
        let context = ModelContext(sourceContainer)
        let capture = Capture(
            id: "cap-src-1",
            categoryId: BuiltInCategory.hazard.rawValue,
            itemName: "临边防护缺失",
            projectNameSnapshot: "厦沙高速",
            siteNameSnapshot: "基坑东侧",
            capturedAt: Date(timeIntervalSince1970: 1_760_000_000),
            lat: 24.79,
            lng: 118.08,
            isArchived: true
        )
        let photo = Photo(
            id: "photo-src-1",
            role: .cover,
            originalPath: "Photos/original/cap-src-1.enc",
            watermarkedPath: "Photos/watermarked/cap-src-1.enc",
            originalHash: BackupHashing.sha256Hex(of: photoPlain),
            thumbPath: nil
        )
        context.insert(capture)
        context.insert(photo)
        photo.capture = capture
        try context.save()

        // 原图与水印图用源密钥加密落盘（水印图内容与原图不同即可）。
        let originalCipher = try sourceCrypto.encrypt(photoPlain)
        let watermarkedCipher = try sourceCrypto.encrypt(Data("带水印成品字节".utf8))
        try sourceStore.write(originalCipher, to: "Photos/original/cap-src-1.enc")
        try sourceStore.write(watermarkedCipher, to: "Photos/watermarked/cap-src-1.enc")

        // 快照 → 主密钥加密 → 清单 → 密码封装 → 组包。
        let payload = try LibrarySerializer.exportPayload(in: context)
        let payloadData = try payload.encoded()
        let libraryCipher = try sourceCrypto.encrypt(payloadData)

        let entries = [
            BackupFileEntry(
                path: "Photos/original/cap-src-1.enc",
                byteCount: originalCipher.count,
                sha256: BackupHashing.sha256Hex(of: originalCipher)
            ),
            BackupFileEntry(
                path: "Photos/watermarked/cap-src-1.enc",
                byteCount: watermarkedCipher.count,
                sha256: BackupHashing.sha256Hex(of: watermarkedCipher)
            ),
        ]
        let manifest = BackupManifest(
            createdAt: Date(timeIntervalSince1970: 1_760_000_500),
            deviceName: "旧手机",
            appVersion: "0.1.0 (1)",
            recordCount: payload.recordCount,
            files: entries
        )
        let envelope = try BackupKeyWrapper.wrap(masterKey: sourceKey, password: password)

        // files/ 的中间目录先建好（Data.write 不自动建目录）。
        for dir in ["files/Photos/original", "files/Photos/watermarked"] {
            try FileManager.default.createDirectory(
                at: packageRoot.appendingPathComponent(dir), withIntermediateDirectories: true
            )
        }
        try manifest.encoded().write(to: packageRoot.appendingPathComponent("manifest.json"))
        try envelope.encoded().write(to: packageRoot.appendingPathComponent("key.wrap"))
        try libraryCipher.write(to: packageRoot.appendingPathComponent("library.enc"))
        try originalCipher.write(to: packageRoot.appendingPathComponent("files/Photos/original/cap-src-1.enc"))
        try watermarkedCipher.write(to: packageRoot.appendingPathComponent("files/Photos/watermarked/cap-src-1.enc"))
        return manifest
    }

    /// 读取清单与封装密钥（恢复编排器的前两步）。
    private func readManifestAndSourceKey(password: String) throws -> (BackupManifest, Data) {
        let manifest = try BackupManifest.decode(from: Data(contentsOf: packageRoot.appendingPathComponent("manifest.json")))
        let envelope = try KeyWrapEnvelope.decode(from: Data(contentsOf: packageRoot.appendingPathComponent("key.wrap")))
        let sourceKey = try BackupKeyWrapper.unwrap(envelope, password: password)
        return (manifest, sourceKey)
    }

    // MARK: 主流程

    /// 不同主密钥的备份恢复到全新设备：
    /// 密码解封 Ks → 逐文件校验 → Ks 解密、Kt 重加密落盘 → 按 id 合并 →
    /// 本机密钥能解开恢复出的文件，源密钥反而解不开。
    func testRestoreBackupFromDifferentMasterKey() throws {
        let manifest = try makeBackupPackage()
        let (readManifest, unwrappedKey) = try readManifestAndSourceKey(password: password)
        XCTAssertEqual(readManifest, manifest)
        XCTAssertEqual(unwrappedKey, sourceKey, "密码应解封出源设备主密钥")

        let sourceCrypto = try FileCrypto(keyData: unwrappedKey)
        let context = ModelContext(targetContainer)

        // 本机引用路径（全新设备为空）。
        let owned = LibrarySerializer.referencedRelPaths(in: context)

        // 逐文件：读包 → 校验 → 决策 → 落盘（编排器的循环体）。
        var restored = 0
        for entry in manifest.files {
            let downloaded = try Data(contentsOf: packageRoot.appendingPathComponent("files/" + entry.path))
            let decision = RestoreFileResolver.resolve(
                entry: entry,
                localData: try? targetStore.read(relPath: entry.path),
                downloadedData: downloaded,
                localPathIsOwned: owned.contains(entry.path),
                keysDiffer: true,
                sourceCrypto: sourceCrypto,
                targetCrypto: targetCrypto
            )
            guard case .writeRestored(let cipher) = decision else {
                return XCTFail("新设备应全部走 writeRestored，实际：\(decision)")
            }
            try targetStore.write(cipher, to: entry.path)
            restored += 1
        }
        XCTAssertEqual(restored, 2)

        // 合并库快照：解密 → 解码 → 按 id 导入。
        let libraryCipher = try Data(contentsOf: packageRoot.appendingPathComponent("library.enc"))
        let payload = try LibraryPayload.decode(from: try sourceCrypto.decrypt(libraryCipher))
        let report = try LibrarySerializer.importPayload(payload, into: context)
        try context.save()
        XCTAssertEqual(report.insertedCounts["Capture"], 1)
        XCTAssertEqual(report.insertedCounts["Photo"], 1)
        XCTAssertEqual(report.conflictsKeptLocal, [])

        // 断言一：本机密钥能解开恢复出的文件，明文逐位一致。
        let restoredCipher = try targetStore.read(relPath: "Photos/original/cap-src-1.enc")
        XCTAssertEqual(try targetCrypto.decrypt(restoredCipher), photoPlain, "本机密钥必须能解开恢复后的文件")

        // 断言二：源密钥已经解不开（整库只剩一把本机密钥）。
        XCTAssertThrowsError(try sourceCrypto.decrypt(restoredCipher))

        // 断言三：记录与关系等价，originalHash 等取证字段原样保留。
        let capture = try XCTUnwrap(
            try context.fetch(FetchDescriptor<Capture>()).first { $0.id == "cap-src-1" }
        )
        XCTAssertEqual(capture.photos.first?.id, "photo-src-1")
        XCTAssertEqual(capture.photos.first?.originalHash, BackupHashing.sha256Hex(of: photoPlain))
        XCTAssertEqual(capture.photos.first?.fileAssets.count, 0, "夹具未建资产行，不误报")
    }

    /// 备份密码不对 → 解封失败，恢复在动任何文件之前就失败。
    func testRestoreWithWrongPasswordFailsBeforeTouchingFiles() throws {
        _ = try makeBackupPackage()
        XCTAssertThrowsError(try readManifestAndSourceKey(password: "记错的密码")) { error in
            XCTAssertEqual(error as? BackupKeyError, .wrongPassword)
        }
        // 目标沙盒仍是空的：密码错了不该落地任何字节。
        XCTAssertEqual(try? targetStore.read(relPath: "Photos/original/cap-src-1.enc"), nil)
    }

    /// 备份包里的文件被篡改（哈希对不上）→ 如实报告校验失败，绝不静默跳过。
    func testCorruptedPackageFileIsReportedAsVerificationFailure() throws {
        _ = try makeBackupPackage()
        let manifest = try BackupManifest.decode(
            from: Data(contentsOf: packageRoot.appendingPathComponent("manifest.json"))
        )
        let sourceCrypto = try FileCrypto(keyData: sourceKey)

        // 篡改密文一个字节（不破坏长度）。
        var tampered = try Data(contentsOf: packageRoot.appendingPathComponent("files/Photos/original/cap-src-1.enc"))
        tampered[0] ^= 0x01

        let entry = manifest.files[0]
        let decision = RestoreFileResolver.resolve(
            entry: entry,
            localData: nil,
            downloadedData: tampered,
            localPathIsOwned: false,
            keysDiffer: true,
            sourceCrypto: sourceCrypto,
            targetCrypto: targetCrypto
        )
        guard case .verificationFailed(let expected, let actual) = decision else {
            return XCTFail("哈希不一致必须报告校验失败，实际：\(decision)")
        }
        XCTAssertEqual(expected, entry.sha256)
        XCTAssertNotEqual(actual, entry.sha256)
    }

    /// 本机已有同 id 记录且字节与备份不同 → 保留本机（非破坏性），如实报告。
    func testOwnedPathWithDifferentBytesKeepsLocal() throws {
        _ = try makeBackupPackage()
        let manifest = try BackupManifest.decode(
            from: Data(contentsOf: packageRoot.appendingPathComponent("manifest.json"))
        )
        let sourceCrypto = try FileCrypto(keyData: sourceKey)

        // 本机该路径已被记录占用，且内容是本机密钥加密的另一张图。
        let localBytes = try targetCrypto.encrypt(Data("本机自己的照片".utf8))
        try targetStore.write(localBytes, to: manifest.files[0].path)

        let downloaded = try Data(contentsOf: packageRoot.appendingPathComponent("files/" + manifest.files[0].path))
        let decision = RestoreFileResolver.resolve(
            entry: manifest.files[0],
            localData: localBytes,
            downloadedData: downloaded,
            localPathIsOwned: true,
            keysDiffer: true,
            sourceCrypto: sourceCrypto,
            targetCrypto: targetCrypto
        )
        XCTAssertEqual(decision, .conflictKeptLocal)
        // 本机文件原样未动。
        XCTAssertEqual(try targetStore.read(relPath: manifest.files[0].path), localBytes)
    }

    /// 本机字节与备份一致但密钥不同（上次恢复的遗留）→ 原地重封装成本机密钥。
    func testMatchingBytesWithDifferentKeyRewrapInPlace() throws {
        _ = try makeBackupPackage()
        let manifest = try BackupManifest.decode(
            from: Data(contentsOf: packageRoot.appendingPathComponent("manifest.json"))
        )
        let sourceCrypto = try FileCrypto(keyData: sourceKey)

        // 本机放的是源密钥加密的同一份密文（模拟旧版恢复遗留）。
        let backupCipher = try Data(contentsOf: packageRoot.appendingPathComponent("files/" + manifest.files[0].path))
        try targetStore.write(backupCipher, to: manifest.files[0].path)

        let decision = RestoreFileResolver.resolve(
            entry: manifest.files[0],
            localData: backupCipher,
            downloadedData: nil,
            localPathIsOwned: true,
            keysDiffer: true,
            sourceCrypto: sourceCrypto,
            targetCrypto: targetCrypto
        )
        guard case .rewrapInPlace(let newCipher) = decision else {
            return XCTFail("应原地重封装，实际：\(decision)")
        }
        XCTAssertEqual(try targetCrypto.decrypt(newCipher), photoPlain, "重封装后本机密钥可解")
    }

    /// 本机字节与备份一致且密钥相同（同一台设备重复恢复）→ 无需任何处理。
    func testMatchingBytesWithSameKeyNeedsNothing() throws {
        _ = try makeBackupPackage()
        let manifest = try BackupManifest.decode(
            from: Data(contentsOf: packageRoot.appendingPathComponent("manifest.json"))
        )
        let decision = RestoreFileResolver.resolve(
            entry: manifest.files[0],
            localData: try sourceStore.read(relPath: manifest.files[0].path),
            downloadedData: nil,
            localPathIsOwned: true,
            keysDiffer: false,
            sourceCrypto: sourceCrypto,
            targetCrypto: sourceCrypto
        )
        XCTAssertEqual(decision, .alreadySynchronized)
    }

    /// 清点器：读得到算哈希，读不到如实记为不可读，不静默丢弃。
    func testScannerReportsUnreadableFiles() throws {
        let cipher = try sourceCrypto.encrypt(photoPlain)
        try sourceStore.write(cipher, to: "Photos/original/a.enc")

        let result = BackupScanner.scanEntries(
            relPaths: ["Photos/original/a.enc", "Photos/original/missing.enc"],
            store: sourceStore
        )
        XCTAssertEqual(result.entries.count, 1)
        XCTAssertEqual(result.entries[0].sha256, BackupHashing.sha256Hex(of: cipher))
        XCTAssertEqual(result.unreadablePaths, ["Photos/original/missing.enc"])
    }

    /// 恢复后照片缩略图可由原图重建（明文落 Caches）。
    func testPhotoThumbnailRebuiltFromRestoredOriginal() throws {
        // 用一张真实可解码的 JPEG 作原图（程序生成纯色位图再编码）。
        // 恢复后的文件已统一为本机密钥加密，所以这里用 targetCrypto / targetStore。
        let width = 64, height = 48
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0.3, green: 0.6, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = context.makeImage()!
        let jpeg = try ThumbnailRenderer().fullSizeJPEGData(from: image)

        let cipher = try targetCrypto.encrypt(jpeg)
        try targetStore.write(cipher, to: "Photos/original/thumb-test.enc")

        let thumbRoot = targetSandbox.appendingPathComponent("caches")
        let task = ThumbnailRebuildTask(
            photoId: "photo-thumb-1",
            originalPath: "Photos/original/thumb-test.enc",
            thumbAssetPath: "Caches/thumbs/photo-thumb-1@512.jpg",
            isVideo: false
        )
        let rebuilt = BackupThumbnailRebuilder.rebuildPhotoThumbnails(
            [task], store: targetStore, crypto: targetCrypto, thumbRootURL: thumbRoot
        )
        XCTAssertEqual(rebuilt, 1)

        let thumbURL = thumbRoot.appendingPathComponent("thumbs/photo-thumb-1@512.jpg")
        XCTAssertTrue(FileManager.default.fileExists(atPath: thumbURL.path), "缩略图应落到缓存目录")
    }

    /// 清单里登记的哈希与本机复算一致（备份包内文件的哈希对密文算，任何人可复算）。
    func testManifestHashMatchesPackageBytes() throws {
        let manifest = try makeBackupPackage()
        for entry in manifest.files {
            let bytes = try Data(contentsOf: packageRoot.appendingPathComponent("files/" + entry.path))
            XCTAssertNil(BackupVerifier.verify(bytes, expected: entry), "\(entry.path) 应通过校验")
        }
    }
}
