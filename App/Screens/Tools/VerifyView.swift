import AVFoundation
import CryptoKit
import CSCore
import SwiftUI
import Vision
import VisionKit

/// 扫码校验：扫水印上的防伪二维码，复核原图哈希是否一致。
///
/// 二维码内容 = 原图字节（视频为视频字节）的 SHA-256 十六进制（见 `CapturePipeline`）。
/// 校验不做「库里字符串对字符串」的表面比对——找到记录后必须重新取出原图字节
/// 复算哈希，才能证明文件本身没有被改动。
struct VerifyView: View {
    @EnvironmentObject private var env: AppEnvironment

    /// 校验结论。pass 持有记录本体：结论与记录同时出现在界面上，供留证对照。
    private enum Outcome {
        case pass(Capture)
        case fail(String)
    }

    @State private var permissionChecked = false
    @State private var scannerSupported = false
    @State private var cameraGranted = false
    @State private var scannerError: String?
    @State private var outcome: Outcome?
    @State private var resultThumb: UIImage?
    @State private var manualInput = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if let outcome {
                        resultCard(outcome)
                    } else {
                        scanArea
                    }
                    manualSection
                    if outcome != nil {
                        rescanButton
                    }
                }
                .padding(16)
            }
            .navigationTitle("扫码校验")
            .navigationBarTitleDisplayMode(.inline)
        }
        .task { checkAvailability() }
    }

    // MARK: 扫码区

    @ViewBuilder private var scanArea: some View {
        if permissionChecked, scannerSupported, cameraGranted {
            ZStack {
                QRScannerRepresentable(
                    onPayload: { payload in Task { await submit(payload) } },
                    onUnavailable: { message in
                        // 相机被别的 App 占用等场景：扫描器现场失效，退化到手动输入。
                        scannerError = message
                    }
                )
                ViewfinderCorners()
            }
            .frame(height: 300)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: CSToken.cardRadius, style: .continuous))

            Text("对准水印上的防伪二维码")
                .font(.system(size: 13))
                .foregroundStyle(CSToken.text2)

            if let scannerError {
                Text(scannerError)
                    .font(.system(size: 12))
                    .foregroundStyle(CSToken.danger)
            }
        } else if permissionChecked {
            // DataScanner 不支持（旧机型）或相机权限被拒：退化为手动输入。
            fallbackCard
        } else {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.vertical, 60)
        }
    }

    private var fallbackCard: some View {
        HStack(spacing: 10) {
            Image(systemName: scannerSupported ? "video.badge.exclamationmark" : "qrcode.badge.exclamationmark")
                .font(.system(size: 18))
                .foregroundStyle(CSToken.amber)
            VStack(alignment: .leading, spacing: 3) {
                Text(scannerSupported ? "相机权限未开启" : "此设备不支持扫码")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(CSToken.text)
                Text("可以在下方手动粘贴哈希进行校验")
                    .font(.system(size: 12))
                    .foregroundStyle(CSToken.text2)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .materialCard()
    }

    // MARK: 结果卡

    @ViewBuilder private func resultCard(_ outcome: Outcome) -> some View {
        switch outcome {
        case .pass(let capture):
            VStack(alignment: .leading, spacing: 12) {
                Label("校验通过", systemImage: "checkmark.seal.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(CSToken.success)

                HStack(alignment: .top, spacing: 12) {
                    thumbView
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                    VStack(alignment: .leading, spacing: 5) {
                        Text(CSFormat.timestamp(capture.capturedAt))
                            .font(.system(size: 12))
                            .foregroundStyle(CSToken.text2)
                        HStack(spacing: 5) {
                            Image(systemName: CategoryDisplay.symbol(for: capture.categoryId))
                                .font(.system(size: 11))
                            Text(CategoryDisplay.name(for: capture.categoryId))
                                .font(.system(size: 13, weight: .medium))
                        }
                        .foregroundStyle(CSToken.text)
                        Text("检查项：\(capture.itemName.isEmpty ? "未填写" : capture.itemName)")
                            .font(.system(size: 13))
                            .foregroundStyle(CSToken.text)
                            .lineLimit(2)
                        Text("工程地点：\(siteText(for: capture))")
                            .font(.system(size: 12))
                            .foregroundStyle(CSToken.text2)
                            .lineLimit(2)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(CSToken.success.opacity(0.12), in: RoundedRectangle(cornerRadius: CSToken.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: CSToken.cardRadius, style: .continuous)
                    .strokeBorder(CSToken.success.opacity(0.4), lineWidth: 1)
            )

        case .fail(let reason):
            VStack(alignment: .leading, spacing: 8) {
                Label("未通过", systemImage: "xmark.seal.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(CSToken.danger)
                Text(reason)
                    .font(.system(size: 14))
                    .foregroundStyle(CSToken.text)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(CSToken.danger.opacity(0.12), in: RoundedRectangle(cornerRadius: CSToken.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: CSToken.cardRadius, style: .continuous)
                    .strokeBorder(CSToken.danger.opacity(0.4), lineWidth: 1)
            )
        }
    }

    private var thumbView: some View {
        Group {
            if let resultThumb {
                Image(uiImage: resultThumb)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 22))
                    .foregroundStyle(CSToken.text2)
            }
        }
        .frame(width: 64, height: 64)
        .background(CSToken.panel2, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var rescanButton: some View {
        Button {
            outcome = nil
            resultThumb = nil
            scannerError = nil
        } label: {
            Label("再扫一次", systemImage: "qrcode.viewfinder")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(CSToken.text)
                .frame(maxWidth: .infinity, minHeight: 44)
                .materialCard()
        }
        .buttonStyle(.pressScale)
    }

    // MARK: 手动输入

    private var manualSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("手动输入哈希")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(CSToken.text2)
            HStack(spacing: 10) {
                TextField("粘贴 64 位哈希", text: $manualInput)
                    .font(.system(size: 14, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(10)
                    .background(CSToken.panel, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(CSToken.separator, lineWidth: 1)
                    )

                Button {
                    let content = manualInput
                    Task { await submit(content) }
                } label: {
                    Text("校验")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(CSToken.text)
                        .frame(minWidth: 64, minHeight: 44)
                        .background(CSToken.panel2, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.pressScale)
                .disabled(manualInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    // MARK: 校验逻辑

    @MainActor private func submit(_ raw: String) async {
        let content = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return }
        let result = await verify(content)
        outcome = result
        if case .pass(let capture) = result, let photo = capture.photos.first {
            resultThumb = env.images.thumbnail(for: photo)
        }
    }

    /// 三段校验：先认形态（64 位十六进制才是本 App 的防伪码），
    /// 再查库定位记录，最后取原图字节复算哈希。
    @MainActor private func verify(_ raw: String) async -> Outcome {
        let content = raw.lowercased()
        guard content.count == 64, content.allSatisfy({ $0.isHexDigit }) else {
            return .fail("不是本 App 的防伪码")
        }

        // 库里找记录时连带回收站：误删的记录也可以被扫码核对。
        guard let capture = env.captures(includeTrashed: true)
            .first(where: { $0.photos.first?.originalHash == content }) else {
            return .fail("库中没有这条记录")
        }

        // 找到记录还不够：用原图字节现算 SHA-256 与扫到的内容比对，
        // 才能发现「文件被改过、库没动」的篡改。
        let photo = capture.photos.first!
        let bytes: Data?
        if photo.role == .video {
            bytes = await env.images.videoData(for: photo)
        } else {
            bytes = await env.images.jpegData(for: photo, watermarked: false)
        }
        guard let bytes else {
            return .fail("原图读取失败，无法完成校验")
        }
        let recomputed = SHA256.hash(data: bytes)
            .map { String(format: "%02x", $0) }
            .joined()
        if recomputed == content {
            return .pass(capture)
        }
        return .fail("原图哈希不一致，文件可能被改动")
    }

    private func siteText(for capture: Capture) -> String {
        let parts = [env.projectName(for: capture), env.siteName(for: capture)]
            .filter { !$0.isEmpty }
        return parts.isEmpty ? "未归档工程" : parts.joined(separator: " · ")
    }

    // MARK: 扫码可用性

    /// DataScanner 对机型（A12 以上）与相机权限都有硬要求，两样齐了才嵌扫码器。
    @MainActor private func checkAvailability() {
        scannerSupported = DataScannerViewController.isSupported && DataScannerViewController.isAvailable
        Task {
            let status = AVCaptureDevice.authorizationStatus(for: .video)
            switch status {
            case .authorized:
                cameraGranted = true
            case .notDetermined:
                cameraGranted = await AVCaptureDevice.requestAccess(for: .video)
            default:
                cameraGranted = false
            }
            permissionChecked = true
        }
    }
}

// MARK: - VisionKit 扫码容器

/// VisionKit 扫码器包装。只在支持且已授权的机型上被创建，
/// 不支持时外层直接退化为手动输入，不会走到这里。
private struct QRScannerRepresentable: UIViewControllerRepresentable {
    let onPayload: (String) -> Void
    let onUnavailable: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let controller = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])]
        )
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {
        // DataScanner 需要显式开扫；这里重复调用是安全的（已在扫则无效果）。
        try? controller.startScanning()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onPayload: onPayload, onUnavailable: onUnavailable)
    }

    /// 二维码内容是十六进制哈希字符串，取第一个 barcode 的 payload 即可。
    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onPayload: (String) -> Void
        let onUnavailable: (String) -> Void

        init(onPayload: @escaping (String) -> Void, onUnavailable: @escaping (String) -> Void) {
            self.onPayload = onPayload
            self.onUnavailable = onUnavailable
        }

        func dataScanner(
            _ dataScanner: DataScannerViewController,
            didAdd addedItems: [RecognizedItem],
            allItems: [RecognizedItem]
        ) {
            for item in addedItems {
                if case .barcode(let barcode) = item,
                   let payload = barcode.payloadStringValue, !payload.isEmpty {
                    onPayload(payload)
                    break
                }
            }
        }

        func dataScanner(
            _ dataScanner: DataScannerViewController,
            becameUnavailableWithError error: Error
        ) {
            onUnavailable("扫码器不可用：\(error.localizedDescription)")
        }
    }
}
