import CSCore
import SwiftUI

/// 批量重烧水印确认弹层：先说明影响，确认后逐条重烧并回报真实进度。
///
/// 刻意不走 `env.rebake(_ list:) async` 批量接口——它不回报逐条进度，
/// 只有循环调用单条版本才能把「已处理 i / N」做真。
struct RebakeSheet: View {
    let captures: [Capture]

    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    private enum Phase { case confirm, running, done }

    @State private var phase: Phase = .confirm
    @State private var processed = 0
    @State private var summary = ""

    var body: some View {
        NavigationStack {
            Group {
                switch phase {
                case .confirm: confirmView
                case .running: runningView
                case .done: doneView
                }
            }
            .navigationTitle("重烧水印")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if phase == .confirm {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("取消") { dismiss() }
                    }
                }
            }
            // 重烧中途不允许下滑关闭：半途停止会让部分记录水印新旧不一。
            .interactiveDismissDisabled(phase == .running)
        }
    }

    // MARK: 确认

    private var confirmView: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "paintbrush.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(CSToken.orange)
                Text("批量重烧")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(CSToken.text)
            }
            .padding(.top, 8)

            Text("将用当前水印设置重新生成 \(captures.count) 条记录的水印图。原图保持不变；每次重烧都会写入审计记录。")
                .font(.system(size: 15))
                .foregroundStyle(CSToken.text)
                .fixedSize(horizontal: false, vertical: true)

            Text("视频不做像素级水印，重烧时会自动跳过。")
                .font(.system(size: 12))
                .foregroundStyle(CSToken.text2)

            Spacer()

            HStack(spacing: 12) {
                Button {
                    dismiss()
                } label: {
                    Text("取消")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(CSToken.text)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .materialCard()
                }
                .buttonStyle(.pressScale)

                Button {
                    start()
                } label: {
                    // 红色文字：批量重写水印是影响全库成图的重操作，视觉上要与普通按钮区分。
                    Text("确认重烧")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(CSToken.danger)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .materialCard()
                }
                .buttonStyle(.pressScale)
            }
        }
        .padding(20)
    }

    // MARK: 进度

    private var runningView: some View {
        VStack(spacing: 18) {
            ProgressView(value: Double(processed), total: Double(max(1, captures.count)))
                .progressViewStyle(.linear)
            Text("已处理 \(processed) / \(captures.count)")
                .font(.system(size: 14))
                .foregroundStyle(CSToken.text2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    // MARK: 完成

    private var doneView: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 44))
                .foregroundStyle(CSToken.success)
            Text(summary)
                .font(.system(size: 15))
                .foregroundStyle(CSToken.text)
                .multilineTextAlignment(.center)
            Button {
                dismiss()
            } label: {
                Text("完成")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(
                        CSToken.accent,
                        in: RoundedRectangle(cornerRadius: CSToken.cardRadius, style: .continuous)
                    )
            }
            .buttonStyle(.pressScale)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    // MARK: 执行

    @MainActor private func start() {
        guard phase == .confirm else { return }
        processed = 0
        phase = .running
        Task { await run() }
    }

    /// 逐条重烧。视频没有像素级水印、无从重烧，明确跳过并计数，
    /// 而不是混在 rebake 的失败里让人分不清。
    @MainActor private func run() async {
        var rebaked = 0
        var failed = 0
        var skippedVideos = 0

        for capture in captures {
            if env.isVideo(capture) {
                skippedVideos += 1
            } else if env.rebake(capture) {
                rebaked += 1
            } else {
                failed += 1
            }
            processed += 1
            // 条与条之间让出主线程：进度条才有机会按真实条数刷新。
            await Task.yield()
        }

        // 重烧后磁盘缩略图已换新；清掉内存缓存，图库立即显示重烧后的图，
        // 否则会一直捧着旧位图。
        env.images.clearCache()

        summary = failed > 0
            ? "已重烧 \(rebaked) 条（跳过视频 \(skippedVideos) 条，失败 \(failed) 条）"
            : "已重烧 \(rebaked) 条（跳过视频 \(skippedVideos) 条）"
        phase = .done
    }
}
