import CSCore
import SwiftUI

/// 设置页「可信时间戳（RFC 3161）」独立视图：开关 / TSA 地址 / 队列状态 / 手动补交。
///
/// 产品铁律：拍摄与证据链始终离线完成；时间戳是机会式增强——无网时把待签哈希
/// 排进本地持久化队列（`Evidence/tsa-queue.json`），有网后在此补交。
/// 默认对接公开测试服务 FreeTSA，仅供联调，非司法认可；正式服务待商务询价后替换地址。
struct EvidenceTimestampSettingsView: View {
    @EnvironmentObject private var env: AppEnvironment

    @AppStorage(EvidenceTimestampSettings.enabledKey) private var enabled = false
    @AppStorage(EvidenceTimestampSettings.urlKey)
    private var urlText = EvidenceTimestampSettings.defaultTSAURLString

    @State private var status = TimestampQueueStatus()
    @State private var chainSummary: EvidenceChainSummary?
    @State private var isProcessing = false
    @State private var message: String?

    var body: some View {
        List {
            enabledSection
            urlSection
            queueSection
            noteSection
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(CSToken.bg.ignoresSafeArea())
        .navigationTitle("可信时间戳")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { refresh() }
    }

    // MARK: - 开关

    private var enabledSection: some View {
        Section {
            Toggle(isOn: $enabled) {
                SettingsRowLabel(
                    color: CSToken.iconIndigo,
                    symbol: "checkmark.seal.fill",
                    title: "启用可信时间戳"
                )
            }
            .tint(CSToken.success)
            .accessibilityIdentifier("settings.tsa.enabled")
            Text(EvidenceTimestampSettings.disclaimer)
                .font(.footnote)
                .foregroundStyle(CSToken.text2)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
        } header: {
            Text("RFC 3161 可信时间戳")
        }
    }

    // MARK: - TSA 地址

    private var urlSection: some View {
        Section {
            TextField("https://freetsa.org/tsr", text: $urlText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .font(.system(size: 14, design: .monospaced))
                .accessibilityIdentifier("settings.tsa.url")
            Button("恢复默认地址") {
                urlText = EvidenceTimestampSettings.defaultTSAURLString
            }
            .font(.system(size: 14))
            .foregroundStyle(CSToken.accent)
            .accessibilityIdentifier("settings.tsa.resetURL")
        } header: {
            Text("TSA 服务地址")
        } footer: {
            Text("默认 FreeTSA 公开测试服务，仅供联调；正式商用/司法认可服务待商务询价后替换。仅支持 http:// 或 https:// 地址。")
        }
    }

    // MARK: - 队列状态

    private var queueSection: some View {
        Section {
            statusRow(title: "待补交", value: "\(status.pendingCount) 条", identifier: "settings.tsa.pending")
            statusRow(title: "已取得回执", value: "\(status.receiptCount) 条", identifier: "settings.tsa.receipts")
            if let oldest = status.oldestPendingAt {
                statusRow(title: "最早待补交", value: CSFormat.minute(oldest), identifier: "settings.tsa.oldest")
            }
            if let latest = status.latestReceipt {
                statusRow(
                    title: "最近回执时间",
                    value: CSFormat.minute(latest.genTime),
                    identifier: "settings.tsa.latest"
                )
            }
            if let error = status.lastPendingError, !error.isEmpty {
                Text("最近错误：\(error)")
                    .font(.footnote)
                    .foregroundStyle(CSToken.danger)
                    .lineLimit(3)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .accessibilityIdentifier("settings.tsa.lastError")
            }
            if let summary = chainSummary {
                VStack(alignment: .leading, spacing: 4) {
                    Text("当前链头")
                        .font(.system(size: 13))
                        .foregroundStyle(CSToken.text2)
                    Text(summary.head)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(CSToken.text)
                        .textSelection(.enabled)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("settings.tsa.chainHead")
            }
            enqueueRow
            processRow
            if let message, !message.isEmpty {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(CSToken.text2)
                    .lineLimit(3)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .accessibilityIdentifier("settings.tsa.message")
            }
        } header: {
            Text("队列状态")
        } footer: {
            Text("无网时请求留在本地队列，有网后点「立即补交」逐条提交；成功即生成回执（含 genTime 与时间戳令牌）。")
        }
    }

    private var enqueueRow: some View {
        Button {
            enqueueChainHead()
        } label: {
            HStack(spacing: 12) {
                SettingsRowLabel(color: CSToken.amber, symbol: "tray.and.arrow.down.fill", title: "将当前链头加入队列")
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(CSToken.text2.opacity(0.6))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressScale)
        .accessibilityIdentifier("settings.tsa.enqueue")
    }

    private var processRow: some View {
        Button {
            processPending()
        } label: {
            HStack(spacing: 12) {
                SettingsRowLabel(color: CSToken.success, symbol: "paperplane.fill", title: "立即补交")
                Spacer(minLength: 8)
                if isProcessing {
                    ProgressView()
                        .controlSize(.regular)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressScale)
        .disabled(isProcessing || status.pendingCount == 0)
        .opacity(isProcessing || status.pendingCount == 0 ? 0.5 : 1)
        .accessibilityIdentifier("settings.tsa.process")
    }

    private func statusRow(title: String, value: String, identifier: String) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 15))
                .foregroundStyle(CSToken.text)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 15))
                .foregroundStyle(CSToken.text2)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }

    // MARK: - 说明

    private var noteSection: some View {
        Section("说明") {
            Text("证据链与拍摄始终离线完成；时间戳请求先写本地队列（\(TimestampQueueStore.relPath)），不阻塞拍摄与导出。")
                .font(.footnote)
                .foregroundStyle(CSToken.text2)
            Text("联调模式：客户端解析 TimeStampResp 并核对 messageImprint 与 nonce，不校验证书链签名；正式服务接入时按 TSA 要求补齐签名链校验。")
                .font(.footnote)
                .foregroundStyle(CSToken.text2)
        }
    }

    // MARK: - 操作

    @MainActor
    private func refresh() {
        status = (try? TimestampQueueStore(store: env.store).status()) ?? TimestampQueueStatus()
        chainSummary = EvidenceChainService(store: env.store).syncSummary(in: env.context)
    }

    @MainActor
    private func enqueueChainHead() {
        let chainService = EvidenceChainService(store: env.store)
        guard let summary = chainService.syncSummary(in: env.context) else {
            message = "证据链状态不可用（可能被篡改或损坏），无法入队"
            refresh()
            return
        }
        chainSummary = summary
        do {
            let entry = try TimestampQueueStore(store: env.store).enqueue(
                hashHex: summary.head,
                label: "chain-head"
            )
            message = "已加入队列：\(entry.hashHex.prefix(16))…"
        } catch let error as TimestampQueueError {
            if case .alreadyCompleted = error {
                message = "当前链头已有时间戳回执"
            } else {
                message = error.errorDescription ?? "入队失败"
            }
        } catch {
            message = "入队失败：\(error.localizedDescription)"
        }
        refresh()
    }

    @MainActor
    private func processPending() {
        guard !isProcessing else { return }
        let raw = EvidenceTimestampSettings.configuredURLString()
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            message = "TSA 地址无效：请输入 http:// 或 https:// 开头的地址"
            return
        }
        isProcessing = true
        message = nil
        Task { @MainActor in
            let service = TimestampQueueService(store: env.store)
            let result = await service.processPending(tsaURL: url)
            isProcessing = false
            if result.submitted.isEmpty && result.failed.isEmpty {
                message = result.lastError ?? "队列为空，无需补交"
            } else if result.failed.isEmpty {
                message = "补交成功 \(result.submitted.count) 条"
            } else {
                let detail = result.lastError.map { "：\($0)" } ?? ""
                message = "成功 \(result.submitted.count) 条，失败 \(result.failed.count) 条\(detail)"
            }
            refresh()
        }
    }
}
