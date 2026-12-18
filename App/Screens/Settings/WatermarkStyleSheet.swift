import SwiftUI
import CSCore

/// 水印样式弹层：位置 / 字号倍数 / 底衬透明度 / 文字颜色 / 自定义文案。
///
/// 保存走 `WatermarkStyle.encodedJSON()` 写入 `profile.watermarkStyleJSON`，
/// 与手动调出的配置同一条持久化路径（模板套用、重烧水印都读同一格）。
/// 滑块是连续手势，不逐帧落库；「完成」或下滑关闭时统一保存。
struct WatermarkStyleSheet: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    @State private var position: WatermarkLayout.Position = .bottom
    @State private var fontScale: Double = WatermarkLayout.defaultFontScale
    @State private var backdropOpacity: Double = WatermarkLayout.defaultBackdropOpacity
    /// 文字颜色输入框内容（`#RRGGBB`，非法值保存时退回白色）。
    @State private var hexInput: String = WatermarkLayout.defaultTextColorHex
    /// 自定义文案多行编辑（每行一条，空行忽略）。
    @State private var extraText: String = ""
    /// 状态大字自定义（如「整改中」「停工」）。空 = 默认规则
    /// （有工程「施工中」，没工程「未命名工程」）。
    @State private var statusText: String = ""

    /// 常用状态预设：现场最高频的几种工况，点一下即填。
    private let statusPresets = ["施工中", "停工", "整改中", "完工", "验收中"]

    /// 预设色块。黑字配深色底衬会看不清，需要用户自行调高底衬不透明度。
    private let presets: [(name: String, hex: String)] = [
        ("白", "#FFFFFF"),
        ("黄", "#FFD60A"),
        ("橙", "#FF6B00"),
        ("黑", "#000000"),
    ]

    /// Slider 接收 Double 区间，把 CSCore 的 CGFloat 边界换算一次。
    private var fontScaleRange: ClosedRange<Double> {
        Double(WatermarkLayout.fontScaleRange.lowerBound)
            ... Double(WatermarkLayout.fontScaleRange.upperBound)
    }

    var body: some View {
        NavigationStack {
            List {
                positionSection
                fontSection
                backdropSection
                statusSection
                colorSection
                extraLinesSection
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(CSToken.bg.ignoresSafeArea())
            .navigationTitle("水印样式")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        persist()
                        dismiss()
                    }
                }
            }
            .onAppear(perform: loadFromProfile)
            // 兜底：拖完滑块直接下滑关闭也能保存。
            .onDisappear(perform: persist)
        }
    }

    // MARK: 各组

    private var positionSection: some View {
        Section {
            Picker("位置", selection: $position) {
                Text("顶部").tag(WatermarkLayout.Position.top)
                Text("底部").tag(WatermarkLayout.Position.bottom)
            }
            .pickerStyle(.segmented)
        } header: {
            Text("位置")
        } footer: {
            Text("工地常把主体放在下半部，水印压不住主体时选「顶部」。")
        }
    }

    private var fontSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("字号倍数")
                    Spacer()
                    Text(String(format: "%.1f×", fontScale))
                        .monospacedDigit()
                        .foregroundStyle(CSToken.text2)
                }
                Slider(value: $fontScale, in: fontScaleRange, step: 0.1)
            }
        } header: {
            Text("字号")
        } footer: {
            Text("相对默认字号的倍数；成图与预览按同一公式缩放。")
        }
    }

    private var backdropSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("底衬透明度")
                    Spacer()
                    Text("\(Int((backdropOpacity * 100).rounded()))%")
                        .monospacedDigit()
                        .foregroundStyle(CSToken.text2)
                }
                Slider(value: $backdropOpacity, in: 0 ... 1)
            }
        } header: {
            Text("底衬")
        } footer: {
            Text("纯黑底衬的不透明度，0 为无底衬。")
        }
    }

    /// 状态大字（首行「施工中」）：常用预设一点即填，也支持任意自定义字。
    private var statusSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(statusPresets, id: \.self) { preset in
                        Button {
                            statusText = preset
                        } label: {
                            Text(preset)
                                .font(.system(size: 13, weight: statusText == preset ? .bold : .regular))
                                .foregroundStyle(statusText == preset ? CSToken.orange : CSToken.text)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(
                                    statusText == preset
                                        ? AnyShapeStyle(CSToken.categorySelectedGradient)
                                        : AnyShapeStyle(CSToken.panel2),
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.pressScale)
                    }
                }
                .padding(.vertical, 2)
            }
            .listRowBackground(Color.clear)
            TextField("自定义状态字（留空用默认）", text: $statusText)
                .autocorrectionDisabled()
        } header: {
            Text("状态大字")
        } footer: {
            Text("水印首行的大字状态。留空 = 有工程写「施工中」，没工程写「未命名工程」。")
        }
    }

    private var colorSection: some View {
        Section {
            HStack(spacing: 14) {
                ForEach(presets, id: \.hex) { preset in
                    Button {
                        hexInput = preset.hex
                    } label: {
                        VStack(spacing: 4) {
                            Circle()
                                .fill(Color(hex: hexValue(preset.hex)))
                                .frame(width: 30, height: 30)
                                .overlay(
                                    Circle().strokeBorder(
                                        isSelected(preset.hex)
                                            ? CSToken.accent
                                            : CSToken.separator,
                                        lineWidth: 2
                                    )
                                )
                            Text(preset.name)
                                .font(.caption2)
                                .foregroundStyle(CSToken.text2)
                        }
                    }
                    .buttonStyle(.pressScale)
                }
                Spacer(minLength: 8)
                TextField("#RRGGBB", text: $hexInput)
                    .font(.system(.body, design: .monospaced))
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 110)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.characters)
                    .onSubmit(normalizeHexInput)
            }
        } header: {
            Text("文字颜色")
        } footer: {
            Text("预设四色或输入 #RRGGBB；非法输入保存时退回白色。")
        }
    }

    private var extraLinesSection: some View {
        Section {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $extraText)
                    .frame(minHeight: 88)
                    .scrollContentBackground(.hidden)
                    .foregroundStyle(CSToken.text)
                if extraText.isEmpty {
                    Text("每行一条，追加在水印字段之后")
                        .font(.body)
                        .foregroundStyle(CSToken.text2.opacity(0.5))
                        .padding(.top, 8)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
        } header: {
            Text("自定义文案")
        } footer: {
            Text("空行与首尾空白自动忽略。")
        }
    }

    // MARK: 数据

    private func loadFromProfile() {
        let style = WatermarkStyle.decoded(from: env.profile().watermarkStyleJSON)
        position = style.position
        // 存值可能越界（旧版本写入），夹回滑块区间避免 Slider 行为异常。
        fontScale = min(
            max(Double(style.fontScale), fontScaleRange.lowerBound),
            fontScaleRange.upperBound
        )
        backdropOpacity = min(max(style.backdropOpacity, 0), 1)
        extraText = style.extraLines.joined(separator: "\n")
        statusText = style.statusTitle ?? ""
        hexInput = WatermarkLayout.normalizedHexColor(style.textColorHex)
            ?? WatermarkLayout.defaultTextColorHex
    }

    /// 组装当前样式并落库；非法的 #RRGGBB 退回默认白（渲染层同样兜底，双保险）。
    private func persist() {
        normalizeHexInput()
        let lines = extraText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let style = WatermarkStyle(
            fontScale: CGFloat(fontScale),
            textColorHex: hexInput,
            backdropOpacity: backdropOpacity,
            extraLines: lines,
            position: position,
            statusTitle: statusText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil
                : statusText.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        env.profile().watermarkStyleJSON = style.encodedJSON()
        env.save()
    }

    // MARK: 颜色小工具

    private func hexValue(_ hex: String) -> UInt32 {
        UInt32(hex.dropFirst(), radix: 16) ?? 0xFFFFFF
    }

    private func isSelected(_ hex: String) -> Bool {
        hexInput.uppercased() == hex.uppercased()
    }

    /// 规范化输入；不合法直接退回白色并写回输入框，让用户立刻看到结果。
    private func normalizeHexInput() {
        let normalized = WatermarkLayout.normalizedHexColor(hexInput)
            ?? WatermarkLayout.defaultTextColorHex
        hexInput = normalized
    }
}
