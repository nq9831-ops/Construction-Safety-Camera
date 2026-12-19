import CoreGraphics
import CryptoKit
import CSCore
import Foundation
import ImageIO

// MARK: - 备份格式测试向量生成器
//
// 用 CSCore 的真实格式层（BackupManifest / KeyWrapEnvelope / LibraryPayload /
// FileCrypto / BackupKeyWrapper / BackupHashing）生成 docs/vectors/ 下的加密样本，
// 配套 docs/backup-format-spec-v1.md §9 的测试向量章节。
//
// 运行：swift run csc-vectors   （在仓库根目录执行，输出写 docs/vectors/）
//
// 确定性约定：密钥、盐、密码、日期、id、媒体明文全部取固定值；GCM nonce 由
// 加密标签派生固定 12 字节（仅向量生成器如此，生产 FileCrypto / BackupKeyWrapper
// 每次随机生成 nonce、绝不重用）。因此整套样本逐字节可复现：重复运行生成器
// 应得到与仓库冻结样本完全一致的字节（git diff 干净）。

// MARK: 固定参数（README.md 与规范同步）

/// 源设备主密钥 Ks（0x01…0x20）。
let masterKey = Data((0x01...0x20))
/// 目标设备主密钥 Kt（0x21…0x40），仅用于 README 的重加密演练，不出现在备份包里。
let localKey = Data((0x21...0x40))
/// 备份密码。
let password = "csc-vector-2026"
/// 错误密码（case-3 失败路径用）。
let wrongPassword = "wrong-password"
/// 固定盐（0x00…0x1F，32 字节）。真实 App 每次封装随机生成；向量用固定值让 KEK 可复现。
let salt = Data((0x00...0x1F))
let iterations = BackupKeyWrapper.defaultIterations // 600_000

// MARK: 向量专用确定性加密（固定 nonce，仅用于可重复冻结样本）

let masterSymmetricKey = SymmetricKey(data: masterKey)

/// 由标签派生固定 12 字节 nonce（SHA-256 前 12 字节）。标签在全套生成流程内唯一。
func vectorNonce(_ label: String) throws -> AES.GCM.Nonce {
    let digest = SHA256.hash(data: Data(label.utf8))
    return try AES.GCM.Nonce(data: Data(digest.prefix(12)))
}

/// 用主密钥 Ks 加密并输出 AES-GCM combined（与 `FileCrypto.encrypt` 同形态）。
func vectorEncrypt(_ plaintext: Data, label: String) throws -> Data {
    let sealed = try AES.GCM.seal(plaintext, using: masterSymmetricKey, nonce: try vectorNonce(label))
    guard let combined = sealed.combined else { throw FileCryptoError.sealFailed }
    return combined
}

/// 用封装密钥 KEK 封装主密钥，输出与 `BackupKeyWrapper.wrap` 同形态的信封。
func vectorWrapEnvelope(wrapKey: Data, label: String) throws -> KeyWrapEnvelope {
    let sealed = try AES.GCM.seal(
        masterKey, using: SymmetricKey(data: wrapKey), nonce: try vectorNonce(label))
    guard let combined = sealed.combined else { throw BackupKeyError.pbkdf2Failed }
    return KeyWrapEnvelope(iterations: iterations, salt: salt, wrapped: combined)
}

let deviceName = "vector-source-iphone"
let appVersion = "0.1.0 (1)"
/// manifest.createdAt / exportedAt 等全部固定日期。
let d1 = Date(timeIntervalSince1970: 1_760_000_000) // 工程创建
let d2 = Date(timeIntervalSince1970: 1_760_000_100) // 照片记录 capturedAt
let d3 = Date(timeIntervalSince1970: 1_760_000_200) // 视频记录 capturedAt
let d4 = Date(timeIntervalSince1970: 1_760_000_300) // 审计 at
let d5 = Date(timeIntervalSince1970: 1_760_000_400) // 词条 createdAt
let d6 = Date(timeIntervalSince1970: 1_760_000_500) // case-5 分包商/隐患 createdAt
let d7 = Date(timeIntervalSince1970: 1_760_100_000) // case-5 整改时限 deadline
let d8 = Date(timeIntervalSince1970: 1_760_100_500) // case-5 治理方案时限 majorPlanDeadline
let d9 = Date(timeIntervalSince1970: 1_760_000_600) // case-5 整改前记录 capturedAt
let d10 = Date(timeIntervalSince1970: 1_760_000_700) // case-5 整改后记录 capturedAt
let exportedAt = Date(timeIntervalSince1970: 1_760_001_000)
let manifestCreatedAt = Date(timeIntervalSince1970: 1_760_001_500)

// MARK: 输出目录

let repoRoot = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let vectorsRoot = repoRoot.appendingPathComponent("docs/vectors", isDirectory: true)
try FileManager.default.createDirectory(at: vectorsRoot, withIntermediateDirectories: true)

func clearAndMakeDir(_ name: String) throws -> URL {
    let url = vectorsRoot.appendingPathComponent(name, isDirectory: true)
    try? FileManager.default.removeItem(at: url)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func write(_ data: Data, to url: URL) throws {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url, options: .atomic)
}

// MARK: 媒体明文（确定性合成）

/// 纯色位图 → JPEG（走 CSCore 缩略图渲染器的 JPEG 编码路径）。
func solidJPEG(width: Int, height: Int, red: CGFloat, green: CGFloat, blue: CGFloat) throws -> Data {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = context.makeImage()!
    return try ThumbnailRenderer().fullSizeJPEGData(from: image)
}

/// 确定性伪随机字节（模拟视频内容：格式层不解析媒体，向量只验证字节搬运）。
func patternBytes(count: Int, seed: (Int) -> UInt8) -> Data {
    Data((0..<count).map { seed($0) })
}

/// 8×8 纯色 PNG（CaptureDTO.mapTileData 的样本，走 ImageIO PNG 编码）。
func tinyPNG() throws -> Data {
    let width = 8, height = 8
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = context.makeImage()!
    let outData = CFDataCreateMutable(nil, 0)!
    let destination = CGImageDestinationCreateWithData(
        outData, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    CGImageDestinationFinalize(destination)
    return outData as Data
}

let photoPlain = try solidJPEG(width: 64, height: 48, red: 0.3, green: 0.6, blue: 0.2)
let photoWatermarkedPlain = try solidJPEG(width: 80, height: 60, red: 0.7, green: 0.2, blue: 0.1)
let videoPlain = patternBytes(count: 2048) { UInt8(($0 * 31 + 7) % 251) }
let videoWatermarkedPlain = patternBytes(count: 4096) { UInt8(($0 * 17 + 99) % 253) }
let mapTile = try tinyPNG()

// case-5（分包商 + 隐患）的整改前/后证据明文：四张互不相同的纯色 JPEG。
let hazardBeforePlain = try solidJPEG(width: 64, height: 48, red: 0.9, green: 0.5, blue: 0.1)
let hazardBeforeWatermarkedPlain = try solidJPEG(width: 80, height: 60, red: 0.5, green: 0.3, blue: 0.1)
let hazardAfterPlain = try solidJPEG(width: 64, height: 48, red: 0.1, green: 0.6, blue: 0.9)
let hazardAfterWatermarkedPlain = try solidJPEG(width: 80, height: 60, red: 0.1, green: 0.3, blue: 0.5)

// MARK: 密钥派生（打印进 README 的期望中间值）

let kek = try BackupKeyWrapper.deriveWrapKey(password: password, salt: salt, iterations: iterations)
let wrongKek = try BackupKeyWrapper.deriveWrapKey(
    password: wrongPassword, salt: salt, iterations: iterations)

// MARK: case-1：空库（未做任何种子数据的真空库）

let emptyPayload = LibraryPayload(
    exportedAt: exportedAt,
    projects: [], sites: [], categories: [], templates: [], watermarkRules: [],
    captures: [], photos: [], fileAssets: [], tags: [], auditLogs: [],
    userProfile: nil, checklistItems: [])

// MARK: case-2：1 照片记录 + 1 视频记录 + 全套支撑实体
//
// 实体取值对齐测试夹具与真实库的形态：栏目名与 App 层 CategoryDisplay 一致，
// 内置词条直接取 CSCore 的 BuiltInChecklist.items（与真机装机补种同源）。

let categoryNames: [(BuiltInCategory, String)] = [
    (.dailyPatrol, "日常巡检"), (.hazard, "隐患记录"), (.rectifyBefore, "整改前"),
    (.rectifyAfter, "整改后"), (.preShiftBriefing, "班前教育"), (.specialEquipment, "特种设备"),
    (.edgeOpening, "临边洞口"), (.fireHotWork, "消防动火"), (.civilizedConstruction, "文明施工"),
]

let photoRelOriginal = "Photos/original/cap-vector-photo.enc"
let photoRelWatermarked = "Photos/watermarked/cap-vector-photo.enc"
let videoRelOriginal = "Videos/cap-vector-video.enc"
let videoRelWatermarked = "Videos/cap-vector-video-wm.enc"
let photoThumbRel = "Caches/thumbs/photo-vector-photo@512.jpg"
let videoThumbRel = "Caches/thumbs/photo-vector-video@512.jpg"

let beforeRelOriginal = "Photos/original/cap-vector-before.enc"
let beforeRelWatermarked = "Photos/watermarked/cap-vector-before.enc"
let afterRelOriginal = "Photos/original/cap-vector-after.enc"
let afterRelWatermarked = "Photos/watermarked/cap-vector-after.enc"

var checklist: [ChecklistItemDTO] = []
var checklistSeed = 0
for group in BuiltInChecklist.items {
    for (index, name) in group.names.enumerated() {
        checklistSeed += 1
        checklist.append(
            ChecklistItemDTO(
                id: String(format: "chk-vector-%04d", checklistSeed),
                name: name, categoryId: group.categoryId, isBuiltIn: true,
                sortOrder: index, createdAt: d5))
    }
}

let richPayload = LibraryPayload(
    exportedAt: exportedAt,
    projects: [ProjectDTO(
        id: "proj-vector-1", name: "厦沙高速", createdAt: d1,
        scale: .large,
        fullTitle: "中铁十二局集团厦沙高速项目部",
        noticePrefix: "厦沙安字第",
        departmentName: "安全质量部",
        parentCompanyTitle: "中铁十二局集团第一工程有限公司")],
    sites: [SiteDTO(id: "site-vector-1", name: "基坑东侧", lat: 24.79, lng: 118.08, projectId: "proj-vector-1")],
    categories: categoryNames.enumerated().map { index, entry in
        CategoryDTO(id: entry.0.rawValue, name: entry.1, sortOrder: index)
    },
    templates: [TemplateDTO(
        id: "tpl-vector-1", name: "隐患模板", layoutJSON: "{\"a\":1}",
        isBuiltIn: false, categoryId: BuiltInCategory.hazard.rawValue)],
    watermarkRules: [WatermarkRuleDTO(
        id: "rule-vector-1", fieldKey: "time", label: "时间", sourceRaw: "system",
        isRequired: true, sortOrder: 1, templateId: "tpl-vector-1")],
    captures: [
        CaptureDTO(
            id: "cap-vector-photo", projectId: "proj-vector-1", siteId: "site-vector-1",
            categoryId: BuiltInCategory.hazard.rawValue, templateId: "tpl-vector-1",
            itemName: "临边防护缺失", projectNameSnapshot: "厦沙高速", siteNameSnapshot: "基坑东侧",
            capturedAt: d2, lat: 24.79, lng: 118.08,
            addressCache: "厦门市同安区S206(云洋路)", note: nil, altitude: 32, heading: 137,
            locationAccuracy: 5, weatherText: "晴 29°C", mapTileData: mapTile,
            deletedAt: nil, isArchived: true,
            tagIds: ["tag-vector-1", "tag-vector-2"],
            provenance: .camera, subcontractorID: nil),
        CaptureDTO(
            id: "cap-vector-video", projectId: "proj-vector-1", siteId: "site-vector-1",
            categoryId: BuiltInCategory.dailyPatrol.rawValue, templateId: nil,
            itemName: "塔吊附着装置检查", projectNameSnapshot: "厦沙高速", siteNameSnapshot: "基坑东侧",
            capturedAt: d3, lat: 24.79, lng: 118.08,
            addressCache: "厦门市同安区S206(云洋路)", note: nil, altitude: nil, heading: nil,
            locationAccuracy: nil, weatherText: nil, mapTileData: nil,
            deletedAt: nil, isArchived: false, tagIds: [],
            provenance: .imported, subcontractorID: nil),
    ],
    photos: [
        PhotoDTO(
            id: "photo-vector-photo", roleRaw: PhotoRole.cover.rawValue,
            originalPath: photoRelOriginal, watermarkedPath: photoRelWatermarked,
            originalHash: BackupHashing.sha256Hex(of: photoPlain),
            thumbPath: photoThumbRel, durationSeconds: nil, captureId: "cap-vector-photo"),
        PhotoDTO(
            id: "photo-vector-video", roleRaw: PhotoRole.video.rawValue,
            originalPath: videoRelOriginal, watermarkedPath: videoRelWatermarked,
            originalHash: BackupHashing.sha256Hex(of: videoPlain),
            thumbPath: videoThumbRel, durationSeconds: 12.5, captureId: "cap-vector-video"),
    ],
    fileAssets: [
        FileAssetDTO(id: "asset-vector-photo-original", kindRaw: FileAssetKind.original.rawValue,
                     relPath: photoRelOriginal, isEncrypted: true,
                     byteSize: photoPlain.count, photoId: "photo-vector-photo"),
        FileAssetDTO(id: "asset-vector-photo-watermarked", kindRaw: FileAssetKind.watermarked.rawValue,
                     relPath: photoRelWatermarked, isEncrypted: true,
                     byteSize: photoWatermarkedPlain.count, photoId: "photo-vector-photo"),
        FileAssetDTO(id: "asset-vector-photo-thumb", kindRaw: FileAssetKind.thumb.rawValue,
                     relPath: photoThumbRel, isEncrypted: false, byteSize: 0,
                     photoId: "photo-vector-photo"),
        FileAssetDTO(id: "asset-vector-video-original", kindRaw: FileAssetKind.original.rawValue,
                     relPath: videoRelOriginal, isEncrypted: true,
                     byteSize: videoPlain.count, photoId: "photo-vector-video"),
        FileAssetDTO(id: "asset-vector-video-watermarked", kindRaw: FileAssetKind.watermarked.rawValue,
                     relPath: videoRelWatermarked, isEncrypted: true,
                     byteSize: videoWatermarkedPlain.count, photoId: "photo-vector-video"),
        FileAssetDTO(id: "asset-vector-video-thumb", kindRaw: FileAssetKind.thumb.rawValue,
                     relPath: videoThumbRel, isEncrypted: false, byteSize: 0,
                     photoId: "photo-vector-video"),
    ],
    tags: [
        TagDTO(id: "tag-vector-1", name: "临边防护", colorHex: "#FF6B00"),
        TagDTO(id: "tag-vector-2", name: "2#楼东侧", colorHex: "#0A84FF"),
    ],
    auditLogs: [AuditLogDTO(
        id: "log-vector-1", actionRaw: AuditAction.move.rawValue, field: "projectId",
        fromValue: nil, toValue: "proj-vector-1", at: d4, captureId: "cap-vector-photo")],
    userProfile: UserProfileDTO(
        id: "user-profile-singleton", inspectorName: "王工", faceIdEnabled: true,
        defaultProjectId: "proj-vector-1",
        watermarkFieldKeys: ["time", "gps"], watermarkStyleJSON: "{\"fontScale\":1.2}",
        itemNameRequired: true, weatherEnabled: false, mapTileEnabled: true,
        quickCaptureEnabled: false, video4KEnabled: false, micMuted: true,
        icloudSyncEnabled: false, themeModeRaw: ThemeMode.dark.rawValue,
        hasSeenOnboarding: true),
    checklistItems: checklist)

// MARK: case-5：分包商 + 专职安全员 + 隐患（含整改前后证据引用）
//
// 覆盖批次 A 三个新实体的全部 DTO 字段：分包商（在册/清退两种状态、配比人数）、
// 专职安全员（持证/未持证）、隐患（编号/时限/五要素/整改前后 Capture 引用）。
// 模板/规则/标签/词条/配置省略（空数组/缺省键），聚焦新 section 本身。

let case5Payload = LibraryPayload(
    exportedAt: exportedAt,
    projects: [ProjectDTO(id: "proj-vector-1", name: "厦沙高速", createdAt: d1)],
    sites: [], categories: categoryNames.enumerated().map { index, entry in
        CategoryDTO(id: entry.0.rawValue, name: entry.1, sortOrder: index)
    },
    templates: [], watermarkRules: [],
    captures: [
        CaptureDTO(
            id: "cap-vector-before", projectId: "proj-vector-1", siteId: nil,
            categoryId: BuiltInCategory.rectifyBefore.rawValue, templateId: nil,
            itemName: "整改前现状", projectNameSnapshot: "厦沙高速", siteNameSnapshot: "基坑东侧",
            capturedAt: d9, lat: 24.79, lng: 118.08,
            addressCache: "厦门市同安区S206(云洋路)", note: nil, altitude: nil, heading: nil,
            locationAccuracy: nil, weatherText: nil, mapTileData: nil,
            deletedAt: nil, isArchived: true, tagIds: [],
            provenance: .lockscreen, subcontractorID: "sub-vector-1"),
        CaptureDTO(
            id: "cap-vector-after", projectId: "proj-vector-1", siteId: nil,
            categoryId: BuiltInCategory.rectifyAfter.rawValue, templateId: nil,
            itemName: "整改后复核", projectNameSnapshot: "厦沙高速", siteNameSnapshot: "基坑东侧",
            capturedAt: d10, lat: 24.79, lng: 118.08,
            addressCache: "厦门市同安区S206(云洋路)", note: nil, altitude: nil, heading: nil,
            locationAccuracy: nil, weatherText: nil, mapTileData: nil,
            deletedAt: nil, isArchived: true, tagIds: [],
            provenance: .camera, subcontractorID: "sub-vector-1"),
    ],
    photos: [
        PhotoDTO(
            id: "photo-vector-before", roleRaw: PhotoRole.before.rawValue,
            originalPath: beforeRelOriginal, watermarkedPath: beforeRelWatermarked,
            originalHash: BackupHashing.sha256Hex(of: hazardBeforePlain),
            thumbPath: nil, durationSeconds: nil, captureId: "cap-vector-before"),
        PhotoDTO(
            id: "photo-vector-after", roleRaw: PhotoRole.after.rawValue,
            originalPath: afterRelOriginal, watermarkedPath: afterRelWatermarked,
            originalHash: BackupHashing.sha256Hex(of: hazardAfterPlain),
            thumbPath: nil, durationSeconds: nil, captureId: "cap-vector-after"),
    ],
    fileAssets: [
        FileAssetDTO(id: "asset-vector-before-original", kindRaw: FileAssetKind.original.rawValue,
                     relPath: beforeRelOriginal, isEncrypted: true,
                     byteSize: hazardBeforePlain.count, photoId: "photo-vector-before"),
        FileAssetDTO(id: "asset-vector-before-watermarked", kindRaw: FileAssetKind.watermarked.rawValue,
                     relPath: beforeRelWatermarked, isEncrypted: true,
                     byteSize: hazardBeforeWatermarkedPlain.count, photoId: "photo-vector-before"),
        FileAssetDTO(id: "asset-vector-after-original", kindRaw: FileAssetKind.original.rawValue,
                     relPath: afterRelOriginal, isEncrypted: true,
                     byteSize: hazardAfterPlain.count, photoId: "photo-vector-after"),
        FileAssetDTO(id: "asset-vector-after-watermarked", kindRaw: FileAssetKind.watermarked.rawValue,
                     relPath: afterRelWatermarked, isEncrypted: true,
                     byteSize: hazardAfterWatermarkedPlain.count, photoId: "photo-vector-after"),
    ],
    tags: [], auditLogs: [], userProfile: nil, checklistItems: [],
    subcontractors: [
        SubcontractorDTO(
            id: "sub-vector-1", name: "模板脚手架分包", managerName: "赵队长",
            phone: "13800000001", workerCount: 120,
            qualification: "模板脚手架专业承包不分等级",
            statusRaw: SubcontractorStatus.onRecord.rawValue, createdAt: d6,
            projectId: "proj-vector-1"),
        SubcontractorDTO(
            id: "sub-vector-2", name: "土方退场分包", managerName: nil, phone: nil,
            workerCount: 0, qualification: nil,
            statusRaw: SubcontractorStatus.discharged.rawValue, createdAt: d6,
            projectId: "proj-vector-1"),
    ],
    subcontractorOfficers: [
        SubcontractorOfficerDTO(
            id: "off-vector-1", name: "张安全员", phone: "13900000001",
            isCertified: true, subcontractorId: "sub-vector-1"),
        SubcontractorOfficerDTO(
            id: "off-vector-2", name: "李安全员", phone: nil,
            isCertified: false, subcontractorId: "sub-vector-1"),
    ],
    hazards: [
        HazardDTO(
            id: "hz-vector-1", projectId: "proj-vector-1",
            number: "安字第 261219-01 号", subcontractorId: "sub-vector-1",
            content: "临边防护缺失", location: "2#楼东侧 12 层临边",
            rectificationAdvice: "补装定型化防护栏杆", deadline: d7, issuedBy: "王工",
            statusRaw: HazardStatus.open.rawValue, noticeNumber: "安字第 261219-01 号",
            createdAt: d6,
            majorMeasures: "卸载+加密监测",
            majorResponsibility: "模板脚手架分包（责任人：赵队长）",
            majorFunds: "安全文明施工费列支",
            majorPlanDeadline: d8, majorEmergencyPlan: "按应急预案 A-3 执行",
            beforeCaptureIds: ["cap-vector-before"], afterCaptureIds: ["cap-vector-after"]),
    ])

// MARK: 组包（与 BackupRestoreFlowTests 的组包路径同构）

let crypto = try FileCrypto(keyData: masterKey)

func buildPackage(
    _ payload: LibraryPayload,
    media: [(relPath: String, plain: Data)],
    label: String
) throws -> (
    manifestData: Data, envelopeData: Data, libraryCipher: Data, payloadData: Data,
    entries: [BackupFileEntry], media: [(relPath: String, cipher: Data)]
) {
    // 快照明文只编码一次：encoded() 不设 sortedKeys，两次调用键序不作承诺——
    // 加密用的明文与写进 plaintext/ 的参照必须是同一份字节。
    let payloadData = try payload.encoded()
    let libraryCipher = try vectorEncrypt(payloadData, label: "\(label)/library.enc")

    let ciphers: [(String, Data)] = try media.map { relPath, plain in
        (relPath, try vectorEncrypt(plain, label: "\(label)/\(relPath)"))
    }
    let entries = ciphers.map { relPath, cipher in
        BackupFileEntry(
            path: relPath, byteCount: cipher.count,
            sha256: BackupHashing.sha256Hex(of: cipher))
    }
    let manifest = BackupManifest(
        createdAt: manifestCreatedAt, deviceName: deviceName, appVersion: appVersion,
        recordCount: payload.recordCount, files: entries)
    let envelope = try vectorWrapEnvelope(wrapKey: kek, label: "\(label)/key.wrap")
    return (
        try manifest.encoded(), try envelope.encoded(), libraryCipher, payloadData, entries,
        ciphers.map { ($0.0, $0.1) }
    )
}

let case2Media: [(relPath: String, plain: Data)] = [
    (photoRelOriginal, photoPlain),
    (photoRelWatermarked, photoWatermarkedPlain),
    (videoRelOriginal, videoPlain),
    (videoRelWatermarked, videoWatermarkedPlain),
]
let case5Media: [(relPath: String, plain: Data)] = [
    (beforeRelOriginal, hazardBeforePlain),
    (beforeRelWatermarked, hazardBeforeWatermarkedPlain),
    (afterRelOriginal, hazardAfterPlain),
    (afterRelWatermarked, hazardAfterWatermarkedPlain),
]

let case1 = try buildPackage(emptyPayload, media: [], label: "case-1")
let case2 = try buildPackage(richPayload, media: case2Media, label: "case-2")
let case5 = try buildPackage(case5Payload, media: case5Media, label: "case-5")

// MARK: 写盘

let case1Dir = try clearAndMakeDir("case-1-empty-library")
try write(case1.manifestData, to: case1Dir.appendingPathComponent("manifest.json"))
try write(case1.envelopeData, to: case1Dir.appendingPathComponent("key.wrap"))
try write(case1.libraryCipher, to: case1Dir.appendingPathComponent("library.enc"))

let case2Dir = try clearAndMakeDir("case-2-photo-video")
try write(case2.manifestData, to: case2Dir.appendingPathComponent("manifest.json"))
try write(case2.envelopeData, to: case2Dir.appendingPathComponent("key.wrap"))
try write(case2.libraryCipher, to: case2Dir.appendingPathComponent("library.enc"))
for (relPath, cipher) in case2.media {
    try write(cipher, to: case2Dir.appendingPathComponent("files/\(relPath)"))
}

// case-3：与 case-1 相同的三个固定文件（自包含，密码错误失败路径）。
let case3Dir = try clearAndMakeDir("case-3-wrong-password")
try write(case1.manifestData, to: case3Dir.appendingPathComponent("manifest.json"))
try write(case1.envelopeData, to: case3Dir.appendingPathComponent("key.wrap"))
try write(case1.libraryCipher, to: case3Dir.appendingPathComponent("library.enc"))

// case-4：case-2 的包，但照片原图密文第 0 字节翻转（哈希校验失败路径）。
let case4Dir = try clearAndMakeDir("case-4-corrupted-file")
try write(case2.manifestData, to: case4Dir.appendingPathComponent("manifest.json"))
try write(case2.envelopeData, to: case4Dir.appendingPathComponent("key.wrap"))
try write(case2.libraryCipher, to: case4Dir.appendingPathComponent("library.enc"))
var corruptedOriginal = case2.media[0].1
corruptedOriginal[0] ^= 0x01
for (index, (relPath, cipher)) in case2.media.enumerated() {
    let bytes = index == 0 ? corruptedOriginal : cipher
    try write(bytes, to: case4Dir.appendingPathComponent("files/\(relPath)"))
}

// case-5：分包商 + 专职安全员 + 隐患（批次 A 实体的完整样本）。
let case5Dir = try clearAndMakeDir("case-5-subcontractor-hazard")
try write(case5.manifestData, to: case5Dir.appendingPathComponent("manifest.json"))
try write(case5.envelopeData, to: case5Dir.appendingPathComponent("key.wrap"))
try write(case5.libraryCipher, to: case5Dir.appendingPathComponent("library.enc"))
for (relPath, cipher) in case5.media {
    try write(cipher, to: case5Dir.appendingPathComponent("files/\(relPath)"))
}

// 明文参照（实现方解密后应逐字节等于的文件）。
let plainDir = try clearAndMakeDir("plaintext")
try write(photoPlain, to: plainDir.appendingPathComponent("photo-original.jpg"))
try write(photoWatermarkedPlain, to: plainDir.appendingPathComponent("photo-watermarked.jpg"))
try write(videoPlain, to: plainDir.appendingPathComponent("video-original.bin"))
try write(videoWatermarkedPlain, to: plainDir.appendingPathComponent("video-watermarked.bin"))
try write(hazardBeforePlain, to: plainDir.appendingPathComponent("hazard-before-original.jpg"))
try write(hazardBeforeWatermarkedPlain, to: plainDir.appendingPathComponent("hazard-before-watermarked.jpg"))
try write(hazardAfterPlain, to: plainDir.appendingPathComponent("hazard-after-original.jpg"))
try write(hazardAfterWatermarkedPlain, to: plainDir.appendingPathComponent("hazard-after-watermarked.jpg"))
// 与加密入参同一份字节（见 buildPackage 内的说明）。
try write(case1.payloadData, to: plainDir.appendingPathComponent("library-case-1.json"))
try write(case2.payloadData, to: plainDir.appendingPathComponent("library-case-2.json"))
try write(case5.payloadData, to: plainDir.appendingPathComponent("library-case-5.json"))

// MARK: 汇总输出（README.md 的期望中间值从这里抄）

let iso = ISO8601DateFormatter()
func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

print("== 固定参数 ==")
print("masterKey(Ks) hex : \(hex(masterKey))")
print("localKey(Kt)  hex : \(hex(localKey))")
print("password          : \(password)")
print("wrongPassword     : \(wrongPassword)")
print("salt hex          : \(hex(salt))")
print("salt base64       : \(salt.base64EncodedString())")
print("iterations        : \(iterations)")
print("kek hex           : \(hex(kek))")
print("wrongKek hex      : \(hex(wrongKek))")
print("exportedAt ISO    : \(iso.string(from: exportedAt))")
print("manifestCreatedAt : \(iso.string(from: manifestCreatedAt))")
print("case1.recordCount : \(emptyPayload.recordCount)")
print("case2.recordCount : \(richPayload.recordCount)")
print("case2.checklist   : \(checklist.count) 条内置词条")
print("case5.recordCount : \(case5Payload.recordCount)")
print("")
print("== 明文 SHA-256 ==")
for (name, data) in [
    ("photo-original.jpg", photoPlain), ("photo-watermarked.jpg", photoWatermarkedPlain),
    ("video-original.bin", videoPlain), ("video-watermarked.bin", videoWatermarkedPlain),
    ("hazard-before-original.jpg", hazardBeforePlain),
    ("hazard-before-watermarked.jpg", hazardBeforeWatermarkedPlain),
    ("hazard-after-original.jpg", hazardAfterPlain),
    ("hazard-after-watermarked.jpg", hazardAfterWatermarkedPlain),
    ("library-case-1.json", case1.payloadData),
    ("library-case-2.json", case2.payloadData),
    ("library-case-5.json", case5.payloadData),
] {
    print("\(name) len=\(data.count) sha256=\(BackupHashing.sha256Hex(of: data))")
}
print("")
print("== 密文 SHA-256（= 清单 files[].sha256）==")
for entry in case2.entries {
    print("\(entry.path) byteCount=\(entry.byteCount) sha256=\(entry.sha256)")
}
for entry in case5.entries {
    print("\(entry.path) byteCount=\(entry.byteCount) sha256=\(entry.sha256)")
}
print("corrupted(0x01 翻转) sha256=\(BackupHashing.sha256Hex(of: corruptedOriginal))")
print("case-1 library.enc len=\(case1.libraryCipher.count) sha256=\(BackupHashing.sha256Hex(of: case1.libraryCipher))")
print("case-2 library.enc len=\(case2.libraryCipher.count) sha256=\(BackupHashing.sha256Hex(of: case2.libraryCipher))")
print("case-5 library.enc len=\(case5.libraryCipher.count) sha256=\(BackupHashing.sha256Hex(of: case5.libraryCipher))")
print("")
print("== 快速自检 ==")
// 解封往返
let envelope2 = try KeyWrapEnvelope.decode(from: case2.envelopeData)
let unwrapped = try BackupKeyWrapper.unwrap(envelope2, password: password)
print("unwrap(正确密码) == Ks : \(unwrapped == masterKey)")
do {
    _ = try BackupKeyWrapper.unwrap(envelope2, password: wrongPassword)
    print("unwrap(错误密码) 未抛错 : 异常！")
} catch let error as BackupKeyError {
    print("unwrap(错误密码) → \(error) : 符合预期")
}
// 库密文解密
let plainAgain = try crypto.decrypt(case2.libraryCipher)
print("decrypt(library.enc) == 明文 JSON : \(plainAgain == case2.payloadData)")
let plainAgain5 = try crypto.decrypt(case5.libraryCipher)
print("decrypt(case-5 library.enc) == 明文 JSON : \(plainAgain5 == case5.payloadData)")
// 媒体解密
let photoAgain = try crypto.decrypt(case2.media[0].1)
print("decrypt(Photos/original/…) == 明文 JPEG : \(photoAgain == photoPlain)")
// 清单校验
for (index, entry) in case2.entries.enumerated() {
    let failure = BackupVerifier.verify(case2.media[index].1, expected: entry)
    print("verify(\(entry.path)) 通过 : \(failure == nil)")
}
let failure4 = BackupVerifier.verify(corruptedOriginal, expected: case2.entries[0])
print("verify(corrupted) 失败 : \(failure4 != nil)")
print("")
print("输出目录：\(vectorsRoot.path)")
