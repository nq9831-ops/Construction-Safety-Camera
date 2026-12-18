import SwiftUI
import CSCore

/// 水印模板选择弹层：内置模板一键套用「样式 + 字段顺序」，当前已应用的打勾。
///
/// 「已应用」的判定与持久化同源：profile 里解码出的样式与模板逐字段相等，
/// 且字段顺序与模板一致——不做记忆缓存，改了设置勾选就会如实消失。
struct WatermarkTemplatePicker: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    @State private var toastText: String?
    @State private var toastTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(WatermarkTemplate.builtIn) { template in
                        Button {
                            apply(template)
                        } label: {
                            row(for: template)
                        }
                        .buttonStyle(.pressScale)
                    }
                } footer: {
                    Text("点选即套用，只影响之后拍摄与重烧的照片。")
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(CSToken.bg.ignoresSafeArea())
            .navigationTitle("水印模板")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let toastText {
                Text(toastText)
                    .font(.footnote)
                    .foregroundStyle(CSToken.text)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(CSToken.glassStroke, lineWidth: 1))
                    .padding(.bottom, 24)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: toastText)
    }

    // MARK: 行与判定

    private func row(for template: WatermarkTemplate) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(template.name)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(CSToken.text)
                Text(template.summary)
                    .font(.footnote)
                    .foregroundStyle(CSToken.text2)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            if isApplied(template) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(CSToken.accent)
            }
        }
        .contentShape(Rectangle())
    }

    /// 模板 fieldOrder 为 nil 表示「全字段默认顺序」：profile 未设置（nil）
    /// 或恰好等于默认全量顺序，都算与该模板一致。
    private func isApplied(_ template: WatermarkTemplate) -> Bool {
        let current = env.profile()
        guard WatermarkStyle.decoded(from: current.watermarkStyleJSON) == template.style else {
            return false
        }
        if let order = template.fieldOrder {
            return WatermarkFieldCatalog.sanitized(current.watermarkFieldKeys)
                == WatermarkFieldCatalog.sanitized(order)
        }
        let stored = WatermarkFieldCatalog.sanitized(current.watermarkFieldKeys)
        return stored == nil || stored == WatermarkFieldCatalog.sanitized(WatermarkFieldCatalog.labels)
    }

    // MARK: 套用

    private func apply(_ template: WatermarkTemplate) {
        let current = env.profile()
        current.watermarkStyleJSON = template.style.encodedJSON()
        current.watermarkFieldKeys = template.fieldOrder
        env.save()
        showToast("已套用模板；已有照片需重烧水印后生效")
    }

    private func showToast(_ text: String) {
        toastTask?.cancel()
        withAnimation { toastText = text }
        toastTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            guard !Task.isCancelled else { return }
            withAnimation { toastText = nil }
        }
    }
}
