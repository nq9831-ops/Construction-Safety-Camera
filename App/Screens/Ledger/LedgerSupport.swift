import CSCore
import SwiftUI
import UIKit

// MARK: - 模块私有令牌

extension CSToken {
    /// 统计卡数字的渐变（深 白 → #B9C6D8 / 浅 #1C1C1E → #6B7A8C，设计稿 `.stat .s b`）。
    /// 基础层令牌没有这组值，用独立命名避免与其它模块的令牌扩展撞名。
    static let ledgerStatNumberGradient = LinearGradient(
        colors: [
            Color(light: 0x1C1C1E, dark: 0xFFFFFF),
            Color(light: 0x6B7A8C, dark: 0xB9C6D8),
        ],
        startPoint: .top,
        endPoint: .bottom
    )
}

// MARK: - 缩略图内存缓存

/// 列表缩略图的内存缓存。
///
/// `ImageLoader.thumbnail(for:)` 是同步解码且不缓存，网格每次重绘都逐格解码
/// 512px JPEG 会拖慢滚动；这里用 NSCache 兜一层（内存吃紧自动逐出）。
/// 磁盘上的明文缩略图仍是唯一事实来源，这里只缓存解码结果，绝不触碰原图解密链路。
@MainActor
final class LedgerThumbCache: ObservableObject {
    private let cache = NSCache<NSString, UIImage>()

    init() {
        cache.countLimit = 400
        cache.totalCostLimit = 128 * 1024 * 1024
    }

    /// 只读明文缩略图；拿不到（缓存文件被系统回收、无缩略图）返回 nil，调用方显示灰底占位。
    func image(for photo: Photo, loader: ImageLoader) -> UIImage? {
        let key = photo.id as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let image = loader.thumbnail(for: photo) else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }
}

// MARK: - 详情呈现载荷

/// `.fullScreenCover(item:)` 的载荷：列表 + 起始下标一起带走，
/// 详情页左右滑动的范围就是调用方当时的筛选结果。
struct LedgerDetailPayload: Identifiable {
    let captures: [Capture]
    let startIndex: Int

    var id: String { captures[startIndex].id }

    /// 按记录 id 在列表里定位下标；找不到（记录刚被删除等）返回 nil，不弹详情。
    static func of(_ captures: [Capture], capture: Capture) -> LedgerDetailPayload? {
        guard let index = captures.firstIndex(where: { $0.id == capture.id }) else { return nil }
        return LedgerDetailPayload(captures: captures, startIndex: index)
    }
}

// MARK: - 图库分组模型

/// 「全部」级网格的一个分组（日期 / 工程 / 栏目），组内按拍摄时间倒序。
struct LedgerGroup: Identifiable {
    let id: String
    let title: String
    let captures: [Capture]
}

/// 月 / 年汇总级的一张卡片。
struct LedgerSummary: Identifiable {
    let id: String
    let title: String
    let count: Int
    let cover: Capture
    let year: Int
    let month: Int?
}

// MARK: - 记录行

/// 相簿条目与搜索结果共用的行：缩略图 + 检查项 + 时间 + 栏目（橙色）。
struct LedgerCaptureRow: View {
    let capture: Capture
    let thumbs: LedgerThumbCache

    @EnvironmentObject private var env: AppEnvironment

    var body: some View {
        HStack(spacing: 12) {
            thumbnail
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(itemTitle)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(capture.itemName.isEmpty ? CSToken.text2 : CSToken.text)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    Text(CSFormat.minute(capture.capturedAt))
                        .font(.system(size: 11))
                        .foregroundStyle(CSToken.text2)
                    Text(CategoryDisplay.name(for: capture.categoryId))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(CSToken.orange)
                }
            }
            Spacer(minLength: 0)
            if env.isVideo(capture) {
                Image(systemName: "play.circle")
                    .font(.system(size: 15))
                    .foregroundStyle(CSToken.text2)
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }

    /// 检查项允许为空（现场先拍、回头再补）：空时如实写「未填写检查项」，不编造。
    private var itemTitle: String {
        capture.itemName.isEmpty ? "（未填写检查项）" : capture.itemName
    }

    @ViewBuilder private var thumbnail: some View {
        if let photo = capture.photos.first, let image = thumbs.image(for: photo, loader: env.images) {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            Rectangle().fill(CSToken.panel2)
        }
    }
}

// MARK: - 条件 overlay

extension View {
    /// 按条件叠加角标 overlay：让网格角标的组合可以平铺成链，不至于嵌套成塔。
    @ViewBuilder
    func ledgerOverlay(
        alignment: Alignment,
        if condition: Bool,
        @ViewBuilder content: () -> some View
    ) -> some View {
        if condition {
            overlay(alignment: alignment, content: content)
        } else {
            self
        }
    }
}
