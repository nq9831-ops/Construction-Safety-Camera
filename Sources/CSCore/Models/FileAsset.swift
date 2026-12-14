import Foundation
import SwiftData

/// 文件资产类型。一张照片对应三个资产，各自独立加密与统计体积。
public enum FileAssetKind: String, CaseIterable, Sendable {
    /// 原图（HEIC，纯净，用于防伪哈希）
    case original
    /// 水印图（JPEG，烧录后成品）
    case watermarked
    /// 缩略图（小尺寸，供台账滚动；见 baseline §5 Wave 2 的缓存层）
    case thumb
}

/// 落盘文件的一条记录。路径为相对沙盒根目录的相对路径，便于迁移与备份。
@Model
public final class FileAsset {
    @Attribute(.unique) public var id: String
    public var kindRaw: String
    public var relPath: String
    public var isEncrypted: Bool
    public var byteSize: Int

    public var photo: Photo?

    public var kind: FileAssetKind {
        get { FileAssetKind(rawValue: kindRaw) ?? .watermarked }
        set { kindRaw = newValue.rawValue }
    }

    public init(
        id: String = UUID().uuidString,
        kind: FileAssetKind,
        relPath: String,
        isEncrypted: Bool = true,
        byteSize: Int = 0
    ) {
        self.id = id
        self.kindRaw = kind.rawValue
        self.relPath = relPath
        self.isEncrypted = isEncrypted
        self.byteSize = byteSize
    }
}
