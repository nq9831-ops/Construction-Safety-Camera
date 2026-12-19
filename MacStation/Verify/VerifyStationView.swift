import CSCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 验真站

/// 拖拽照片/视频进窗口 → SHA-256 → 与当前已导入库比对：
/// 命中显示记录详情；未命中解析文件内防伪二维码比对「码内哈希 == 文件哈希」；
/// 结果可导出一页《校验报告》PDF。
struct VerifyStationView: View {
    @EnvironmentObject private var store: PackageLibraryStore

    @State private var results: [VerificationEngine.VerificationResult] = []
    @State private var isProcessing = false
    @State private var isDragOver = false
    @State private var notice: String?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(spacing: 14) {
                    dropZone
                    if let notice {
                        noticeBanner(notice)
                    }
                    if results.isEmpty {
                        emptyResults
                    } else {
                        ForEach(results) { result in
                            resultCard(result)
                        }
                    }
                }
                .padding(20)
            }
        }
        .background(MSToken.bg)
        .frame(minWidth: 820, minHeight: 600)
    }

    // MARK: 头部

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.seal.fill")
                .foregroundStyle(MSToken.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text("验真站")
                    .font(.headline)
                    .foregroundStyle(MSToken.text)
                Text(compareSourceText)
                    .font(.caption)
                    .foregroundStyle(MSToken.text2)
            }
            Spacer()
            if isProcessing {
                ProgressView()
                    .controlSize(.small)
            }
            Button {
                pickFiles()
            } label: {
                Label("选择文件…", systemImage: "folder")
            }
            .controlSize(.regular)
            if !results.isEmpty {
                Button("清空结果") {
                    results = []
                    notice = nil
                }
                .controlSize(.regular)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var compareSourceText: String {
        if let package = store.activePackage {
            return "比对库：\(package.displayName)（\(package.recordCount) 条记录）"
        }
        return "未导入备份包：只做文件内防伪码自洽校验，不做库比对"
    }

    // MARK: 拖放区

    private var dropZone: some View {
        VStack(spacing: 10) {
            Image(systemName: isDragOver ? "arrow.down.doc.fill" : "square.and.arrow.down.on.square")
                .font(.system(size: 40))
                .foregroundStyle(isDragOver ? MSToken.accent : MSToken.text2)
            Text(isDragOver ? "松开即开始校验" : "把照片或视频拖到这里")
                .font(.title3.weight(.medium))
                .foregroundStyle(MSToken.text)
            Text("支持照片与视频，可多选。校验只读文件字节计算 SHA-256，不改动文件。")
                .font(.callout)
                .foregroundStyle(MSToken.text2)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .background(
            RoundedRectangle(cornerRadius: MSToken.cardRadius, style: .continuous)
                .fill(isDragOver ? MSToken.accent.opacity(0.08) : MSToken.panel.opacity(0.6))
        )
        .overlay(
            RoundedRectangle(cornerRadius: MSToken.cardRadius, style: .continuous)
                .strokeBorder(
                    isDragOver ? MSToken.accent : MSToken.separator,
                    style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])
                )
        )
        .onDrop(of: [.fileURL], isTargeted: $isDragOver) { providers in
            handleDrop(providers)
        }
    }

    private func noticeBanner(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(MSToken.amber)
            Text(text)
                .font(.callout)
                .foregroundStyle(MSToken.text)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(MSToken.amber.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var emptyResults: some View {
        VStack(spacing: 8) {
            Text("还没有校验结果")
                .font(.callout)
                .foregroundStyle(MSToken.text2)
            Text("拖入或选择文件后，这里会列出每份文件：命中记录的详情、二维码比对结论，以及可导出的《校验报告》。")
                .font(.footnote)
                .foregroundStyle(MSToken.text2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 480)
        }
        .padding(.vertical, 24)
    }

    // MARK: 结果卡

    private func resultCard(_ result: VerificationEngine.VerificationResult) -> some View {
        let verdict = verdictStyle(result.outcome)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: verdict.icon)
                    .font(.system(size: 22))
                    .foregroundStyle(verdict.color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verdict.title)
                        .font(.headline)
                        .foregroundStyle(verdict.color)
                    Text(verdict.detail)
                        .font(.callout)
                        .foregroundStyle(MSToken.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button {
                    exportReport(result)
                } label: {
                    Label("导出报告", systemImage: "doc.richtext")
                }
                .controlSize(.small)
            }

            // 文件证据
            VStack(alignment: .leading, spacing: 4) {
                row("文件", result.fileName)
                row("大小", MSFormat.byteCount(result.fileSize))
                row("校验时刻", MSFormat.time(result.checkedAt))
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("SHA-256")
                        .foregroundStyle(MSToken.text2)
                        .frame(width: 68, alignment: .leading)
                    Text(result.fileHash)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(MSToken.text)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .font(.caption)
            .padding(10)
            .background(MSToken.panel2.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            // 命中记录详情
            switch result.outcome {
            case .matchedRecord(let record), .derivedWatermark(let record, _):
                recordBlock(record)
            default:
                EmptyView()
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MSToken.panel, in: RoundedRectangle(cornerRadius: MSToken.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: MSToken.cardRadius, style: .continuous)
                .strokeBorder(verdict.color.opacity(0.35), lineWidth: 1)
        )
    }

    private func recordBlock(_ record: VerificationEngine.RecordSummary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("命中记录")
                .font(.caption.weight(.semibold))
                .foregroundStyle(MSToken.text2)
            row("时间", MSFormat.time(record.capturedAt))
            row("栏目", MSCategory.name(for: record.categoryID))
            row("检查项", record.itemName.isEmpty ? "未填写" : record.itemName)
            row("工程", record.projectName)
            row("地点", record.siteName)
            if let note = record.note, !note.isEmpty {
                row("备注", note)
            }
        }
        .font(.caption)
        .padding(10)
        .background(MSToken.panel2.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .foregroundStyle(MSToken.text2)
                .frame(width: 68, alignment: .leading)
            Text(value)
                .foregroundStyle(MSToken.text)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    // MARK: 结论样式

    private func verdictStyle(
        _ outcome: VerificationEngine.Outcome
    ) -> (icon: String, color: Color, title: String, detail: String) {
        switch outcome {
        case .matchedRecord:
            return ("checkmark.seal.fill", MSToken.success, "校验通过", "文件与库中记录逐位一致（拍摄底片未被改动）。")
        case .derivedWatermark:
            return ("checkmark.seal.fill", MSToken.success, "校验通过（水印图）", "文件字节哈希与码内哈希不同属预期（水印烧录改变字节）；防伪码命中的记录在本库中存在。")
        case .selfConsistent:
            return ("qrcode", MSToken.amber, "文件自洽，未命中当前库", "二维码内哈希与文件哈希一致：文件未被改动；但当前备份包里没有这条记录。")
        case .tamperSuspected:
            return ("xmark.seal.fill", MSToken.danger, "防伪校验未通过", "二维码内哈希与文件实际哈希不一致：文件可能被改动。")
        case .noEvidence(let detail):
            return ("questionmark.circle", MSToken.text2, "无有效证据", detail)
        }
    }

    // MARK: 拖放与选择

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }
        isProcessing = true
        for provider in fileProviders {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                var url: URL?
                if let data = item as? Data, let dropped = URL(dataRepresentation: data, relativeTo: nil) {
                    url = dropped
                } else if let dropped = item as? URL {
                    url = dropped
                }
                Task { @MainActor in
                    self.verifyFile(at: url)
                }
            }
        }
        return true
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.title = "选择要验真的文件"
        panel.prompt = "校验"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image, .movie, .video, .mpeg4Movie, .quickTimeMovie, .data]
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        isProcessing = true
        for url in panel.urls {
            verifyFile(at: url)
        }
    }

    /// 单文件校验：哈希与二维码检测在后台，结果回主线程追加。
    private func verifyFile(at url: URL?) {
        guard let url else {
            notice = "有一个拖入项不是可读文件"
            isProcessing = false
            return
        }
        let payload = store.activePayload ?? VerificationEngine.emptyPayload
        Task.detached(priority: .userInitiated) {
            do {
                let result = try VerificationEngine.verify(fileAt: url, payload: payload)
                await MainActor.run {
                    results.insert(result, at: 0)
                    isProcessing = false
                    notice = nil
                }
            } catch {
                await MainActor.run {
                    notice = "读取「\(url.lastPathComponent)」失败：\(error.localizedDescription)"
                    isProcessing = false
                }
            }
        }
    }

    // MARK: 报告导出

    private func exportReport(_ result: VerificationEngine.VerificationResult) {
        let baseName = (result.fileName as NSString).deletingPathExtension
        guard let url = MSPanel.savePDF(suggestedName: "校验报告-\(baseName).pdf") else { return }
        let data = VerificationReportPDF.build(result, packageName: store.activePackage?.displayName ?? "")
        do {
            try data.write(to: url, options: .atomic)
            notice = nil
        } catch {
            notice = "保存报告失败：\(error.localizedDescription)"
        }
    }
}
