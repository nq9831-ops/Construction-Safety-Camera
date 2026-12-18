import AVFoundation
import CSCore
import Foundation

/// 视频播放模型：密文 → 解密成临时明文文件 → `AVPlayer`。
///
/// AVPlayer 只能吃明文文件 URL，而临时文件是**未加密的取证画面**，所以生命周期
/// 必须短而确定：`stop()`（离开详情页）立刻暂停并删除；App 被杀、崩溃、分页容器
/// 预建相邻页这三种漏删场景，由启动时的 `TemporaryVideoCleaner.purge(in:)` 兜底——
/// 它只认 `TemporaryVideoCleaner.prefix` 前缀，因此临时文件名必须以该前缀开头。
///
/// 代次（generation）防串台的理由：`load` 是 async，中途有两次挂起；若用户快速
/// 切换到另一条视频或直接退出，旧的挂起恢复后**不能**再把过期文件和过期播放器
/// 写进属性——每次 load/stop 递增代次，恢复后核对，对不上就静默放弃并清掉自己
/// 刚写出的临时文件。
@MainActor
final class VideoPlayerModel: ObservableObject {

    private let loader: ImageLoader

    /// 就绪后的播放器；nil = 没有可播放内容（解密失败 / 写盘失败 / 尚未加载）。
    @Published private(set) var player: AVPlayer?

    @Published private(set) var isLoading: Bool = false

    /// 当前服务的代次。load 与 stop 都会递增，使一切在途的挂起结果过期。
    private var generation = 0

    /// 本次会话写出的临时明文文件；`stop()` 时删除。
    private var temporaryFile: URL?

    init(loader: ImageLoader) {
        self.loader = loader
    }

    // MARK: - 加载 / 停止

    /// 解密视频并建好播放器。失败静默（`player` 保持 nil），不阻塞界面。
    func load(photo: Photo) async {
        teardown()
        generation += 1
        let ticket = generation
        isLoading = true

        // 主线程先摘纯值：Photo 是 SwiftData 模型，不过隔离边界。
        let photoId = photo.id

        let data = await loader.videoData(for: photo)
        guard ticket == generation else { return } // 已被新的 load / stop 取代，自己退出
        guard let data, !data.isEmpty else {
            isLoading = false
            return
        }

        // 后缀固定用 mov：库里存的是密文（.enc），但解密出来的内容是 AVAssetWriter 写的
        // QuickTime 电影；AVPlayer 靠后缀猜类型，给它 .enc 会直接判成不认识的格式。
        let fileExtension = "mov"
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(TemporaryVideoCleaner.prefix)\(photoId).\(fileExtension)")

        let written = await Self.writeTemporaryFile(data, to: destination)
        guard ticket == generation else {
            // 等待期间被叫停：新调用方管不了这个文件，自己清掉尾巴再退出。
            Self.removeFileIfPresent(written)
            return
        }
        isLoading = false
        guard let written else { return }
        temporaryFile = written
        player = AVPlayer(url: written)
    }

    /// 暂停并删除临时明文文件。离开详情页必须调用。
    func stop() {
        generation += 1
        teardown()
    }

    // MARK: - 私有

    /// 收拾现场：暂停、释放播放器、删临时文件。旧代次的收尾由调用点核对代次后完成。
    private func teardown() {
        player?.pause()
        player = nil
        if let file = temporaryFile {
            Self.removeFileIfPresent(file)
            temporaryFile = nil
        }
        isLoading = false
    }

    /// 写临时文件。nonisolated async：阻塞 IO 跑在全局并发执行器上，不占主线程。
    private nonisolated static func writeTemporaryFile(_ data: Data, to url: URL) async -> URL? {
        removeFileIfPresent(url) // 同名残留（上次崩溃漏删）先清掉再原子写
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            removeFileIfPresent(url) // 半截文件不留盘：临时目录里的明文宁可少不可烂
            return nil
        }
    }

    private nonisolated static func removeFileIfPresent(_ url: URL?) {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
