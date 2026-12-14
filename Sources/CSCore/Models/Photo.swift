import Foundation
import SwiftData

/// 照片在一组记录中的角色。场景 B（全景+特写）与场景 C（整改前后）靠此区分。
public enum PhotoRole: String, CaseIterable, Sendable {
    case cover
    case detail
    case before
    case after
    /// 视频。没有水印图（视频不做像素级烧录），`durationSeconds` 记录时长。
    case video
}

/// 单张照片。一条 `Capture` 可以有 0..n 张。
///
/// 原图与水印图分离存放；`originalHash` 记录的是**编码后文件字节**的 SHA-256，
/// 不是解压后的原始像素——事后补算无证明力，故拍摄瞬间计算并落库。
@Model
public final class Photo {
    @Attribute(.unique) public var id: String
    public var roleRaw: String
    public var originalPath: String
    public var watermarkedPath: String
    public var originalHash: String?
    public var thumbPath: String?

    /// 视频时长（秒）。照片为 `nil`。
    ///
    /// 放在 `Photo` 而不是 `Capture`：时长是媒体自身的属性，一条记录将来若同时
    /// 含照片与视频，把时长挂在记录上就说不清是谁的。
    public var durationSeconds: Double?

    @Relationship(deleteRule: .cascade, inverse: \FileAsset.photo)
    public var fileAssets: [FileAsset] = []

    public var capture: Capture?

    public var role: PhotoRole {
        get { PhotoRole(rawValue: roleRaw) ?? .cover }
        set { roleRaw = newValue.rawValue }
    }

    public init(
        id: String = UUID().uuidString,
        role: PhotoRole = .cover,
        originalPath: String,
        watermarkedPath: String,
        originalHash: String? = nil,
        thumbPath: String? = nil,
        durationSeconds: Double? = nil
    ) {
        self.id = id
        self.roleRaw = role.rawValue
        self.originalPath = originalPath
        self.watermarkedPath = watermarkedPath
        self.originalHash = originalHash
        self.thumbPath = thumbPath
        self.durationSeconds = durationSeconds
    }
}
