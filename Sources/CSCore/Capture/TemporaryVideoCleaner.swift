import Foundation

/// 临时播放文件的清理。
///
/// 播放视频必须把密文解密成明文 `.mov` 才能交给 `AVPlayer`，而那是**未加密的
/// 取证画面**。`VideoPlayerModel.stop()` 会在离开详情页时删掉自己那份，但三种情况
/// 会漏：App 被杀、崩溃、分页容器预建了相邻页。所以启动时扫一遍兜底。
///
/// 前缀是唯一约定，必须与 `VideoPlayerModel` 里生成文件名的地方保持一致。
public enum TemporaryVideoCleaner {

    /// 临时播放文件的文件名前缀。
    public static let prefix = "play-"

    /// 删除目录下所有临时播放文件，返回实际删除的数量。
    ///
    /// 目录不存在或不可读时安静返回 0——这是启动路径上的清理，
    /// 不该因为一次失败把用户挡在 App 外面。
    @discardableResult
    public static func purge(in directory: URL) -> Int {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            return 0
        }
        var removed = 0
        for name in names where name.hasPrefix(prefix) {
            let url = directory.appendingPathComponent(name)
            if (try? FileManager.default.removeItem(at: url)) != nil {
                removed += 1
            }
        }
        return removed
    }
}
