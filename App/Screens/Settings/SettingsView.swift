import SwiftUI
import CSCore

/// 设置页：拍摄人 / 拍摄（水印与录制开关）/ 隐私与安全 / 同步 / 工程与地点 / 关于。
///
/// 所有设置项直接读写 `UserProfile` 单例（@Model 可观察，属性变化会刷新界面），
/// 每次修改后立即 `env.save()` 落库——现场环境弹层随时可能被来电打断，
/// 不能依赖「关闭弹层时才保存」。
struct SettingsView: View {
    @EnvironmentObject private var env: AppEnvironment

    // MARK: 弹层与状态

    @State private var showInspectorEditor = false
    @State private var showFieldsSheet = false
    @State private var showTemplatePicker = false
    @State private var showStorageInfo = false
    @State private var showNetworkInfo = false
    /// Face ID 验证失败提示（非 nil 时弹 alert）。
    @State private var faceIDFailureMessage: String?

    /// 可信时间文案存在 UserDefaults，@Model 观察不到；出现与校准结束时手动刷新。
    @State private var timeStatusText = TimeSync.statusText
    @State private var isCalibrating = false

    private var profile: UserProfile { env.profile() }

    // MARK: 界面

    var body: some View {
        NavigationStack {
            List {
                titleSection
                complianceCalendarSection
                appearanceSection
                inspectorSection
                captureSection
                privacySection
                // 云备份分组自带「团队协作」预留行及其说明弹层。
                CloudBackupSectionView()
                BackupHealthSettingsSection()
                projectSection
                StorageAuditSection()
                aboutSection
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(CSToken.bg.ignoresSafeArea())
            // 大标题用渐变字画在列表首行（系统大标题上不了渐变），导航栏整条隐藏。
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showInspectorEditor) { InspectorNameSheet() }
            .sheet(isPresented: $showFieldsSheet) { WatermarkFieldsSheet() }
            .sheet(isPresented: $showTemplatePicker) { WatermarkTemplatePicker() }
            .sheet(isPresented: $showStorageInfo) { storageInfoSheet }
            .sheet(isPresented: $showNetworkInfo) { networkInfoSheet }
            .alert("无法开启启动解锁", isPresented: faceIDAlertPresented) {
                Button("好", role: .cancel) {}
            } message: {
                Text(faceIDFailureMessage ?? "验证未通过")
            }
            .onAppear { timeStatusText = TimeSync.statusText }
        }
    }

    // MARK: 大标题

    /// 系统大标题无法应用渐变前景，改为放进列表首组、随内容滚动。
    private var titleSection: some View {
        Section {
            Text("设置")
                .font(.system(size: CSToken.largeTitleSize, weight: .bold))
                .gradientText(CSToken.largeTitleGradient)
                .frame(maxWidth: .infinity, alignment: .leading)
                .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 0, trailing: 20))
                .listRowBackground(Color.clear)
        }
    }

    // MARK: 拍摄人

    private var inspectorSection: some View {
        Section("拍摄人") {
            SettingsValueRow(
                color: CSToken.iconGray,
                symbol: "person.crop.circle",
                title: "拍摄人姓名",
                value: profile.inspectorName.isEmpty ? "未设置" : profile.inspectorName,
                showChevron: true,
                identifier: "settings.inspector"
            ) {
                showInspectorEditor = true
            }
        }
    }

    // MARK: 拍摄（九行）

    private var captureSection: some View {
        Section("拍摄") {
            SettingsToggleRow(
                color: CSToken.amber, symbol: "checkmark.circle.fill",
                title: "拍摄前必须填写检查项", identifier: "settings.required",
                isOn: toggleBinding(\.itemNameRequired)
            )
            SettingsToggleRow(
                color: CSToken.accent, symbol: "cloud.sun.fill",
                title: "水印显示天气", identifier: "settings.weather",
                isOn: toggleBinding(\.weatherEnabled)
            )
            SettingsValueRow(
                color: CSToken.iconRed, symbol: "text.alignleft",
                title: "水印字段",
                value: "\(enabledFieldCount) 项",
                showChevron: true,
                identifier: "settings.fields"
            ) {
                showFieldsSheet = true
            }
            SettingsValueRow(
                color: CSToken.iconCyan, symbol: "paintbrush.fill",
                title: "水印模板",
                showChevron: true,
                identifier: "settings.template"
            ) {
                showTemplatePicker = true
            }
            timeSyncRow
            SettingsToggleRow(
                color: CSToken.success, symbol: "map.fill",
                title: "小地图", identifier: "settings.map",
                isOn: toggleBinding(\.mapTileEnabled)
            )
            SettingsToggleRow(
                color: CSToken.iconPurple, symbol: "bolt.fill",
                title: "快拍模式", identifier: "settings.quick",
                isOn: toggleBinding(\.quickCaptureEnabled)
            )
            SettingsToggleRow(
                color: CSToken.iconRed, symbol: "video.fill",
                title: "录制 4K", identifier: "settings.fourk",
                isOn: toggleBinding(\.video4KEnabled)
            )
            SettingsToggleRow(
                color: CSToken.iconGray, symbol: "mic.slash.fill",
                title: "录像静音", identifier: "settings.mute",
                isOn: toggleBinding(\.micMuted)
            )
            SettingsToggleRow(
                color: CSToken.iconIndigo, symbol: "bell.badge.fill",
                title: "巡查提醒", identifier: "settings.checklistReminder",
                isOn: checklistReminderBinding
            )
        }
    }

    /// 可信时间行：点击重新校准，进行中显示 ProgressView，结束后刷新文案。
    private var timeSyncRow: some View {
        Button {
            recalibrate()
        } label: {
            HStack(spacing: 12) {
                SettingsRowLabel(color: CSToken.iconIndigo, symbol: "clock.fill", title: "可信时间")
                Spacer(minLength: 8)
                if isCalibrating {
                    ProgressView()
                        .controlSize(.regular)
                } else {
                    Text(timeStatusText)
                        .font(.system(size: 15))
                        .foregroundStyle(CSToken.text2)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .multilineTextAlignment(.trailing)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(CSToken.text2.opacity(0.6))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressScale)
        .accessibilityIdentifier("settings.timesync")
    }

    @MainActor
    private func recalibrate() {
        guard !isCalibrating else { return }
        isCalibrating = true
        Task { @MainActor in
            // 校准失败静默保留旧偏移；无论成败都刷新状态文案。
            await TimeSyncService.shared.calibrate()
            timeStatusText = TimeSync.statusText
            isCalibrating = false
        }
    }

    /// 已启用的水印字段数：未设置时即默认全量。
    private var enabledFieldCount: Int {
        WatermarkFieldCatalog.sanitized(profile.watermarkFieldKeys)?.count
            ?? WatermarkFieldCatalog.labels.count
    }

    /// 打开后立即扫一遍当前逾期检查项补排提醒；关闭后撤掉全部待发提醒（不留残余）。
    private var checklistReminderBinding: Binding<Bool> {
        Binding(
            get: { profile.checklistReminderEnabled },
            set: { newValue in
                profile.checklistReminderEnabled = newValue
                env.save()
                env.syncChecklistReminders()
            }
        )
    }

    // MARK: 隐私与安全

    private var privacySection: some View {
        Section("隐私与安全") {
            SettingsToggleRow(
                color: CSToken.iconIndigo, symbol: "faceid",
                title: "启动时用 Face ID 解锁", identifier: "settings.faceid",
                isOn: faceIDBinding
            )
            NavigationLink {
                EvidenceTimestampSettingsView()
            } label: {
                SettingsRowLabel(color: CSToken.iconIndigo, symbol: "checkmark.seal", title: "可信时间戳")
            }
            .accessibilityIdentifier("settings.tsa")
        }
    }

    /// 打开「启动解锁」前必须先通过一次本机验证：防止借手机的人顺手替你上锁。
    /// 验证失败保持关闭并提示；关闭不要求验证（用户本就拿着解锁的手机）。
    private var faceIDBinding: Binding<Bool> {
        Binding(
            get: { profile.faceIdEnabled },
            set: { turningOn in
                if !turningOn {
                    profile.faceIdEnabled = false
                    env.save()
                    return
                }
                Task { @MainActor in
                    if await AppLock.authenticate(reason: "开启启动解锁") {
                        profile.faceIdEnabled = true
                        env.save()
                    } else {
                        faceIDFailureMessage = "验证未通过，启动解锁保持关闭"
                    }
                }
            }
        )
    }

    private var faceIDAlertPresented: Binding<Bool> {
        Binding(
            get: { faceIDFailureMessage != nil },
            set: { if !$0 { faceIDFailureMessage = nil } }
        )
    }

    // MARK: 工程与地点

    private var projectSection: some View {
        Section("工程与地点") {
            NavigationLink {
                ProjectsView()
            } label: {
                SettingsRowLabel(color: CSToken.accent, symbol: "folder", title: "工程与地点管理")
            }
            .accessibilityIdentifier("settings.projects")
            NavigationLink {
                ComplianceCalculatorView()
            } label: {
                SettingsRowLabel(color: CSToken.iconIndigo, symbol: "scalemass", title: "合规配备计算器")
            }
            .accessibilityIdentifier("settings.compliance")
            NavigationLink {
                MajorHazardCriteriaEditor()
            } label: {
                SettingsRowLabel(color: CSToken.iconPurple, symbol: "exclamationmark.octagon", title: "重大隐患判定表维护")
            }
            .accessibilityIdentifier("settings.majorCriteria")
        }
    }

    // MARK: 合规日历

    /// 顶部合规日历卡（批次 C）：两部法规的生效节点，本地日期纯函数
    /// `ComplianceCalendar` 产出文案与倒计时。
    private var complianceCalendarSection: some View {
        Section("合规日历") {
            ForEach(ComplianceCalendar.entries(today: TimeSync.now(), calendar: .current), id: \.title) { entry in
                HStack(spacing: 12) {
                    SettingsRowLabel(
                        color: entry.kind == .inForce ? CSToken.success : CSToken.iconIndigo,
                        symbol: entry.kind == .inForce ? "checkmark.seal.fill" : "calendar.badge.clock",
                        title: entry.title
                    )
                    Spacer(minLength: 8)
                    Text(entry.subtitle)
                        .font(.system(size: 12, weight: entry.kind == .countdown ? .semibold : .regular))
                        .foregroundStyle(entry.kind == .countdown ? CSToken.iconIndigo : CSToken.text2)
                        .lineLimit(2)
                        .multilineTextAlignment(.trailing)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(entry.kind == .inForce ? "settings.calendar.2025" : "settings.calendar.853")
            }
        }
    }

    // MARK: 外观

    /// 主题行：跟随系统 / 浅色 / 深色。走 `env.setThemeMode` 落库并立即全 App 换肤。
    private var appearanceSection: some View {
        Section("外观") {
            HStack(spacing: 12) {
                SettingsRowLabel(
                    color: CSToken.iconPurple,
                    symbol: "circle.lefthalf.filled",
                    title: "主题"
                )
                Spacer(minLength: 8)
                Picker("主题", selection: themeBinding) {
                    ForEach(ThemeMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.menu)
                // 行标题已经写了「主题」，隐藏选择器自带的同名标签，避免显示成「主题 主题」。
                .labelsHidden()
                .font(.system(size: 15))
                .accessibilityIdentifier("settings.theme")
            }
            .contentShape(Rectangle())
        }
    }

    private var themeBinding: Binding<ThemeMode> {
        Binding(
            get: { env.themeMode },
            set: { env.setThemeMode($0) }
        )
    }

    // MARK: 关于

    private var aboutSection: some View {
        Section("关于") {
            Button {
                env.replayOnboarding()
            } label: {
                HStack(spacing: 12) {
                    SettingsRowLabel(color: CSToken.accent, symbol: "questionmark.circle.fill", title: "使用引导")
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(CSToken.accent)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressScale)
            .accessibilityIdentifier("settings.onboarding")
            SettingsValueRow(
                color: CSToken.iconGray, symbol: "info.circle.fill",
                title: "版本",
                value: versionText,
                identifier: "settings.version"
            )
            SettingsValueRow(
                color: CSToken.success, symbol: "lock.fill",
                title: "照片存储",
                value: "仅本机，加密",
                showChevron: true,
                identifier: "settings.storage"
            ) {
                showStorageInfo = true
            }
            SettingsValueRow(
                color: CSToken.iconGray, symbol: "wifi",
                title: "网络",
                value: "仅逆地理编码",
                showChevron: true,
                identifier: "settings.network"
            ) {
                showNetworkInfo = true
            }
            Text("所有数据仅保存在本机")
                .font(.footnote)
                .foregroundStyle(CSToken.text2)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
        }
    }

    private var versionText: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(short) (\(build))"
    }

    // MARK: 通用绑定

    /// 直接写回 profile 单例的布尔字段；写完立即落库。
    private func toggleBinding(_ keyPath: ReferenceWritableKeyPath<UserProfile, Bool>) -> Binding<Bool> {
        Binding(
            get: { env.profile()[keyPath: keyPath] },
            set: { newValue in
                env.profile()[keyPath: keyPath] = newValue
                env.save()
            }
        )
    }

    // MARK: 说明弹层

    private var storageInfoSheet: some View {
        SettingsInfoSheet(
            title: "照片存储",
            icon: "lock.fill",
            color: CSToken.success,
            paragraphs: [
                "照片与视频以 AES-256-GCM 加密后写入本机沙盒，主密钥保存在系统钥匙串。",
                "文件启用 complete 文件保护：设备锁屏后数据不可读取。",
                "密文不随 iCloud 备份上传；只有你显式导出或开启云备份时，加密后的数据才会离开本机。",
            ]
        )
    }

    private var networkInfoSheet: some View {
        SettingsInfoSheet(
            title: "网络",
            icon: "wifi",
            color: CSToken.iconGray,
            paragraphs: [
                "本 App 的全部联网点如下，离线时都会自动降级，不阻塞拍摄：",
                "· 逆地理编码（坐标 → 地址，失败时水印省略地址）",
                "· 天气（默认关，需在设置里手动开启）",
                "· 小地图瓦片（默认关，需在设置里手动开启）",
                "· 可信时间校时（失败时沿用设备时间）",
            ]
        )
    }
}

// MARK: - 拍摄人姓名编辑弹层

struct InspectorNameSheet: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("拍摄人姓名", text: $name)
                } footer: {
                    Text("姓名会烧录进每张照片的水印与取证记录。")
                }
            }
            .scrollContentBackground(.hidden)
            .background(CSToken.bg.ignoresSafeArea())
            .navigationTitle("拍摄人姓名")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        env.profile().inspectorName = trimmed
                        env.save()
                        dismiss()
                    }
                    .bold()
                }
            }
            .onAppear { name = env.profile().inspectorName }
        }
    }
}

// MARK: - 说明型弹层

/// 图标 + 标题 + 若干段落的只读说明，无其他操作。复用于团队协作 / 照片存储 / 网络。
struct SettingsInfoSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let icon: String
    let color: Color
    let paragraphs: [String]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Image(systemName: icon)
                        .font(.system(size: 30, weight: .medium))
                        .foregroundStyle(color)
                        .padding(.top, 12)
                    Text(title)
                        .font(.title3.bold())
                        .foregroundStyle(CSToken.text)
                    ForEach(paragraphs, id: \.self) { paragraph in
                        Text(paragraph)
                            .font(.subheadline)
                            .foregroundStyle(CSToken.text2)
                            .lineSpacing(4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(20)
            }
            .background(CSToken.bg.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
