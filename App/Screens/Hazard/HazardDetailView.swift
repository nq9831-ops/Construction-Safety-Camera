import CSCore
import SwiftData
import SwiftUI

// MARK: - 隐患详情（闭环操作台）

/// 单据详情：状态流转按钮、整改回复代记、整改后照片挂接、重大五要素、
/// 通知单三联单 PDF 生成分享。状态机裁决在 `env.transitionHazard`（CSCore 守门）。
struct HazardDetailView: View {
    @EnvironmentObject private var env: AppEnvironment

    /// SwiftData @Model 可观察：任何字段变化都会刷新本页。
    let hazard: Hazard

    // MARK: 弹层与输入状态

    @State private var reviewInput = ""
    @State private var rejectInput = ""
    @State private var showCloseDialog = false
    @State private var showRejectDialog = false
    @State private var showMajorCriteria = false
    @State private var showAfterPicker = false
    @State private var noticeShareFile: ShareFile?
    @State private var isBuildingNotice = false
    @State private var noticeError: String?

    // 整改回复代记的编辑缓冲（进页面从单据读，点保存写回）。
    @State private var replyText = ""
    @State private var replyItemInputs: [String] = []
    @State private var replyLoaded = false

    // MARK: 派生

    private var isOverdueNow: Bool { HazardStatusUI.isOverdueNow(hazard) }
    private var afterCount: Int { hazard.afterCaptures.count }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                headerCard
                actionsCard
                contentCard
                beforePhotosCard
                replyCard
                afterPhotosCard
                if hazard.status == .major {
                    majorFiveElementsCard
                }
                if hazard.majorReportDeadline != nil {
                    majorReportCard
                }
                reviewHistoryCard
            }
            .padding(16)
            .padding(.bottom, 24)
        }
        .background(CSToken.bg.ignoresSafeArea())
        .navigationTitle("隐患单")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { loadReplyBuffer() }
        .alert("复查销号", isPresented: $showCloseDialog) {
            TextField("复查结论（如：现场已补齐）", text: $reviewInput)
            Button("销号归档") {
                let conclusion = reviewInput.trimmingCharacters(in: .whitespacesAndNewlines)
                _ = env.transitionHazard(
                    hazard,
                    to: .closed,
                    reviewResult: conclusion.isEmpty ? "复查合格，销号" : conclusion
                )
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(afterCount == 0
                ? "尚未挂整改后照片，建议先挂接后再销号。销号后单据归档，不可再改。"
                : "销号后单据归档（终态），不可再改。")
        }
        .alert("复查不合格，退回整改", isPresented: $showRejectDialog) {
            TextField("不合格原因（必填）", text: $rejectInput)
            Button("退回", role: .destructive) {
                let reason = rejectInput.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !reason.isEmpty else { return }
                _ = env.transitionHazard(
                    hazard,
                    to: .open,
                    reviewResult: "复查不合格：\(reason)"
                )
            }
            Button("取消", role: .cancel) {}
        }
        .sheet(isPresented: $showMajorCriteria) {
            MajorHazardCriteriaSheet(hazard: hazard) { checkedIds in
                hazard.majorCriteriaChecked = Array(checkedIds)
                _ = env.transitionHazard(hazard, to: .major)
            }
            .environmentObject(env)
        }
        .sheet(isPresented: $showAfterPicker) {
            AfterPhotoPickerSheet(hazard: hazard)
        }
        .sheet(item: $noticeShareFile) { file in
            NoticeShareView(file: file)
        }
        .alert("通知单生成失败", isPresented: Binding(
            get: { noticeError != nil },
            set: { if !$0 { noticeError = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(noticeError ?? "")
        }
    }

    // MARK: 头卡

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(hazard.number)
                    .font(.system(size: 16, weight: .bold, design: .monospaced))
                    .foregroundStyle(isOverdueNow ? CSToken.danger : CSToken.text)
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: 4)
                statusBadge
                if hazard.isPlacardSupervised {
                    Label("挂牌督办", systemImage: "flag.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(CSToken.danger)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(CSToken.danger.opacity(0.14), in: Capsule())
                }
            }
            HStack(spacing: 14) {
                Label(hazard.subcontractor?.name ?? "未指派", systemImage: "building.2")
                Label(HazardStatusUI.deadlineText(hazard.deadline), systemImage: "clock")
            }
            .font(.system(size: 12))
            .foregroundStyle(CSToken.text2)
            Text("签发 \(CSFormat.timestamp(hazard.createdAt))\(hazard.issuedBy.map { " · 签发人 \($0)" } ?? "")")
                .font(.system(size: 11))
                .foregroundStyle(CSToken.text2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .materialCard()
    }

    private var statusBadge: some View {
        let color = isOverdueNow ? CSToken.danger : HazardStatusUI.color(hazard.status)
        return Text(isOverdueNow ? "超期" : HazardStatusUI.label(hazard.status))
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.14), in: Capsule())
    }

    // MARK: 动作区

    private var actionsCard: some View {
        VStack(spacing: 8) {
            actionButton(
                "生成/分享通知单（三联单）", icon: "doc.richtext",
                tint: CSToken.orange, loading: isBuildingNotice
            ) {
                generateNotice()
            }
            .accessibilityIdentifier("hazard.notice")

            switch hazard.status {
            case .open:
                if isOverdueNow {
                    actionButton("标记超期", icon: "clock.badge.exclamationmark", tint: CSToken.danger) {
                        _ = env.transitionHazard(hazard, to: .overdue)
                    }
                }
                actionButton("标记待复查", icon: "arrow.right.circle", tint: CSToken.accent) {
                    _ = env.transitionHazard(hazard, to: .pendingReview)
                }
                actionButton("判定为重大隐患", icon: "exclamationmark.octagon", tint: CSToken.iconPurple) {
                    showMajorCriteria = true
                }
            case .pendingReview:
                if isOverdueNow {
                    actionButton("标记超期", icon: "clock.badge.exclamationmark", tint: CSToken.danger) {
                        _ = env.transitionHazard(hazard, to: .overdue)
                    }
                }
                actionButton("复查销号（闭环归档）", icon: "checkmark.seal.fill", tint: CSToken.success) {
                    reviewInput = ""
                    showCloseDialog = true
                }
                .accessibilityIdentifier("hazard.close")
                actionButton("复查不合格，退回整改", icon: "arrow.uturn.backward.circle", tint: CSToken.amber) {
                    rejectInput = ""
                    showRejectDialog = true
                }
            case .overdue:
                actionButton("补改完成，申请复查", icon: "arrow.right.circle", tint: CSToken.accent) {
                    _ = env.transitionHazard(hazard, to: .pendingReview)
                }
                actionButton("判定为重大隐患", icon: "exclamationmark.octagon", tint: CSToken.iconPurple) {
                    showMajorCriteria = true
                }
            case .major:
                actionButton("治理完成，提交复查", icon: "arrow.right.circle", tint: CSToken.accent) {
                    _ = env.transitionHazard(hazard, to: .pendingReview)
                }
            case .closed:
                Text("已闭环销号归档（终态）")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(CSToken.success)
            }

            // 挂牌督办：纯人工标记，任何状态下都能打/摘，不挂任何自动化约束。
            actionButton(
                hazard.isPlacardSupervised ? "摘牌" : "标记挂牌督办",
                icon: "flag.fill",
                tint: hazard.isPlacardSupervised ? CSToken.text2 : CSToken.danger
            ) {
                hazard.isPlacardSupervised.toggle()
                env.save()
            }
            .accessibilityIdentifier("hazard.placard")
        }
        .padding(14)
        .materialCard()
    }

    private func actionButton(
        _ title: String, icon: String, tint: Color,
        loading: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack {
                Image(systemName: icon)
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                if loading {
                    ProgressView().tint(tint)
                }
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.horizontal, 14)
            .background(tint, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.pressScale)
    }

    // MARK: 单据内容（可改，通知单同源）

    private var contentCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("单据内容", icon: "doc.text")
            labeledField("隐患内容", binding: optionalBinding(
                { hazard.content },
                { if let value = $0 { hazard.content = value } }
            ))
            labeledField("部位", placeholder: "如 2#楼东侧 12 层临边", binding: optionalBinding(
                { hazard.location },
                { hazard.location = $0 }
            ))
            labeledField("整改建议", binding: optionalBinding(
                { hazard.rectificationAdvice },
                { hazard.rectificationAdvice = $0 }
            ))
            HStack {
                Text("整改时限")
                    .font(.system(size: 12))
                    .foregroundStyle(CSToken.text2)
                DatePicker("", selection: deadlineBinding, displayedComponents: [.date])
                    .labelsHidden()
            }
            Button {
                env.save()
                // 时限可能改了：重排超期提醒。
                HazardReminderScheduler.shared.syncReminder(for: hazard)
            } label: {
                Text("保存修改")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(CSToken.accent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .materialCard()
    }

    /// 时限绑定：nil = 不限期；清空用「不限期」开关不可行时保留日期编辑（如实口径）。
    private var deadlineBinding: Binding<Date> {
        Binding(
            get: { hazard.deadline ?? HazardFlow.defaultDeadline(from: hazard.createdAt, calendar: .current) },
            set: { hazard.deadline = $0 }
        )
    }

    private func labeledField(_ label: String, placeholder: String? = nil, binding: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(CSToken.text2)
            TextField(placeholder ?? label, text: binding, axis: .vertical)
                .font(.system(size: 14))
                .lineLimit(1...4)
                .padding(.horizontal, 10)
                .frame(minHeight: 38)
                .background(CSToken.panel2, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    // MARK: 整改前照片

    @ViewBuilder
    private var beforePhotosCard: some View {
        let captures = hazard.beforeCaptures.sorted { $0.capturedAt < $1.capturedAt }
        if !captures.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle("整改前证据（\((captures.reduce(0) { $0 + $1.photos.count })) 张）", icon: "camera")
                photoStrip(captures)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .materialCard()
        }
    }

    // MARK: 整改回复（安全员代记）

    private var replyCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("整改回复（代记）", icon: "text.bubble")
            Text("回复单 = 引用 \(hazard.number) + 逐条完成情况")
                .font(.system(size: 11))
                .foregroundStyle(CSToken.text2)
            TextEditor(text: $replyText)
                .font(.system(size: 14))
                .frame(minHeight: 80)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(CSToken.panel2, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            ForEach(replyItemInputs.indices, id: \.self) { index in
                HStack(spacing: 8) {
                    Text("\(index + 1).")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(CSToken.text2)
                    TextField("完成情况", text: $replyItemInputs[index])
                        .font(.system(size: 13))
                }
                .padding(.horizontal, 10)
                .frame(minHeight: 36)
                .background(CSToken.panel2, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                Button(role: .destructive) {
                    replyItemInputs.remove(at: index)
                } label: {
                    Image(systemName: "minus.circle")
                        .foregroundStyle(CSToken.danger)
                }
            }
            Button {
                replyItemInputs.append("")
            } label: {
                Label("添加一条完成情况", systemImage: "plus.circle")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(CSToken.accent)
            }
            Button {
                saveReply()
            } label: {
                Label("保存回复", systemImage: "checkmark.circle")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .background(CSToken.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.pressScale)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .materialCard()
    }

    private func loadReplyBuffer() {
        guard !replyLoaded else { return }
        replyLoaded = true
        replyText = hazard.rectificationReply ?? ""
        replyItemInputs = hazard.replyItems
    }

    private func saveReply() {
        hazard.rectificationReply = replyText.trimmingCharacters(in: .whitespacesAndNewlines)
        hazard.replyItems = replyItemInputs
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        env.save()
    }

    // MARK: 整改后照片

    private var afterPhotosCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("整改后证据（\(afterCount) 张）", icon: "checkmark.circle")
            if afterCount > 0 {
                photoStrip(hazard.afterCaptures.sorted { $0.capturedAt < $1.capturedAt })
            } else {
                Text("复查销号前应挂整改后照片；系统按「时间序+同检查项+同分包」自动推荐。")
                    .font(.system(size: 11))
                    .foregroundStyle(CSToken.text2)
            }
            if hazard.status != .closed {
                Button {
                    showAfterPicker = true
                } label: {
                    Label("挂接整改后照片", systemImage: "plus.square.on.square")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(CSToken.success, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.pressScale)
                .accessibilityIdentifier("hazard.after.add")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .materialCard()
    }

    /// 整改前/后共用的照片条：缩略图 + 长按移除挂接。
    private func photoStrip(_ captures: [Capture]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(captures, id: \.id) { capture in
                    VStack(spacing: 3) {
                        if let photo = capture.photos.first,
                           let image = env.images.thumbnail(for: photo) {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 76, height: 76)
                                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        } else {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(CSToken.panel2)
                                .frame(width: 76, height: 76)
                        }
                        Text(CSFormat.monthDay(capture.capturedAt))
                            .font(.system(size: 9))
                            .foregroundStyle(CSToken.text2)
                    }
                    .contextMenu {
                        Button(role: .destructive) {
                            capture.hazardBefore = nil
                            capture.hazardAfter = nil
                            env.save()
                        } label: {
                            Label("移除挂接", systemImage: "link.badge.plus")
                        }
                    }
                }
            }
        }
    }

    // MARK: 重大五要素（853 号令 §17）

    private var majorFiveElementsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                sectionTitle("治理方案五要素", icon: "list.clipboard")
                Spacer()
                if hazard.hasMajorFiveElements {
                    Label("齐备", systemImage: "checkmark.seal.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(CSToken.success)
                } else {
                    Text("待补齐")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(CSToken.amber)
                }
            }
            labeledField("① 治理措施", binding: optionalBinding(
                { hazard.majorMeasures },
                { hazard.majorMeasures = $0 }
            ))
            labeledField("② 责任人/责任单位", binding: optionalBinding(
                { hazard.majorResponsibility },
                { hazard.majorResponsibility = $0 }
            ))
            labeledField("③ 资金安排", binding: optionalBinding(
                { hazard.majorFunds },
                { hazard.majorFunds = $0 }
            ))
            HStack {
                Text("④ 方案时限")
                    .font(.system(size: 12))
                    .foregroundStyle(CSToken.text2)
                DatePicker("", selection: majorPlanDeadlineBinding, displayedComponents: [.date])
                    .labelsHidden()
            }
            labeledField("⑤ 应急预案", binding: optionalBinding(
                { hazard.majorEmergencyPlan },
                { hazard.majorEmergencyPlan = $0 }
            ))
            Button {
                env.save()
            } label: {
                Text("保存五要素")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(CSToken.accent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .materialCard()
    }

    private var majorPlanDeadlineBinding: Binding<Date> {
        Binding(
            get: { hazard.majorPlanDeadline ?? HazardFlow.defaultDeadline(from: hazard.createdAt, calendar: .current) },
            set: { hazard.majorPlanDeadline = $0 }
        )
    }

    // MARK: 重大隐患验收后报告提醒（853号令 §17/18）

    /// 只在 `hazard.majorReportDeadline != nil` 时才会被加入 body——即曾判定为重大且已验收销号。
    @ViewBuilder
    private var majorReportCard: some View {
        if let reportedAt = hazard.majorReportedAt {
            VStack(alignment: .leading, spacing: 6) {
                sectionTitle("验收后报告监管部门", icon: "paperplane")
                Label("已于 \(CSFormat.timestamp(reportedAt)) 标记已报告", systemImage: "checkmark.seal.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(CSToken.success)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .materialCard()
        } else if let deadline = hazard.majorReportDeadline {
            let overdue = hazard.isMajorReportOverdue(now: TimeSync.now())
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle("验收后报告监管部门", icon: "paperplane")
                Text(
                    overdue
                        ? "已超过 853 号令要求的 3 日报告时限（截止 \(CSFormat.timestamp(deadline))），请尽快报告。"
                        : "853 号令要求验收后 3 日内报告监管部门，请在 \(CSFormat.timestamp(deadline)) 前完成。"
                )
                .font(.system(size: 12))
                .foregroundStyle(overdue ? CSToken.danger : CSToken.amber)
                Button {
                    hazard.majorReportedAt = TimeSync.now()
                    env.save()
                    HazardReminderScheduler.shared.syncReminder(for: hazard)
                } label: {
                    Text("标记已报告")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .background(CSToken.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.pressScale)
                .accessibilityIdentifier("hazard.majorReport.mark")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .materialCard()
        }
    }

    // MARK: 复查记录

    @ViewBuilder
    private var reviewHistoryCard: some View {
        if let result = hazard.reviewResult, !result.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                sectionTitle("复查记录", icon: "eye")
                Text(result)
                    .font(.system(size: 13))
                    .foregroundStyle(CSToken.text)
                if let reviewedAt = hazard.reviewedAt {
                    Text(CSFormat.timestamp(reviewedAt))
                        .font(.system(size: 11))
                        .foregroundStyle(CSToken.text2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .materialCard()
        }
    }

    private func sectionTitle(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(CSToken.text)
    }

    private func optionalBinding(
        _ get: @escaping () -> String?,
        _ set: @escaping (String?) -> Void
    ) -> Binding<String> {
        Binding(
            get: { get() ?? "" },
            set: {
                let trimmed = $0.trimmingCharacters(in: .whitespacesAndNewlines)
                set(trimmed.isEmpty ? nil : trimmed)
            }
        )
    }

    // MARK: 通知单 PDF

    private func generateNotice() {
        guard !isBuildingNotice else { return }
        isBuildingNotice = true
        Task {
            // Task 继承本页的 MainActor；照片解密走 images 的后台链路，主线程只等结果。
            let info = await Self.noticeInfo(for: hazard, env: env)
            let data = HazardNoticePDFBuilder().build(info, calendar: .current)
            guard !data.isEmpty else {
                noticeError = "PDF 生成失败，请重试。"
                isBuildingNotice = false
                return
            }
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("Notice-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let name = "整改通知单_\(hazard.number.replacingOccurrences(of: " ", with: "")).pdf"
            let url = dir.appendingPathComponent(name)
            do {
                try data.write(to: url, options: .atomic)
                noticeShareFile = ShareFile(url: url)
            } catch {
                noticeError = error.localizedDescription
            }
            isBuildingNotice = false
        }
    }

    /// 通知单内容装配：抬头取工程配置（parentCompanyTitle / fullTitle）、
    /// 部门名取 departmentName、整改前照片与防伪码取首张整改前证据的封面与原图哈希。
    @MainActor
    static func noticeInfo(for hazard: Hazard, env: AppEnvironment) async -> HazardNoticeInfo {
        let project = env.project(id: hazard.projectId)

        var headerLines: [String] = []
        if let parent = project?.parentCompanyTitle, !parent.isEmpty {
            headerLines.append(parent)
        }
        let fullTitle = project?.fullTitle ?? project?.name ?? "未命名工程"
        headerLines.append(fullTitle)

        var inspectingUnit = fullTitle
        if let department = project?.departmentName, !department.isEmpty {
            inspectingUnit += " \(department)"
        }

        var photo: CGImage?
        var qrPayload: String?
        if let coverPhoto = hazard.beforeCaptures.first?.photos.first {
            photo = await env.images.cgImage(for: coverPhoto, watermarked: true)
            qrPayload = coverPhoto.originalHash
        }

        return HazardNoticeInfo(
            number: hazard.number,
            inspectedUnit: hazard.subcontractor?.name ?? "未指派单位",
            inspectingUnit: inspectingUnit,
            inspectionDate: hazard.createdAt,
            location: hazard.location,
            content: hazard.content,
            rectificationAdvice: hazard.rectificationAdvice,
            deadline: hazard.deadline,
            issuedBy: hazard.issuedBy ?? "未署名",
            headerLines: headerLines,
            beforePhoto: photo,
            qrPayload: qrPayload
        )
    }
}

// MARK: - 分享文件

/// ShareLink 的 sheet(item:) 载体（URL 不自带 Identifiable）。
struct ShareFile: Identifiable {
    let id = UUID()
    let url: URL
}

/// 通知单就绪页：系统分享面板调起（iOS 不直连微信，走系统分享）。
struct NoticeShareView: View {
    let file: ShareFile
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 44))
                .foregroundStyle(CSToken.success)
            Text(file.url.lastPathComponent)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(CSToken.text)
                .multilineTextAlignment(.center)
            Text("三联单共 3 页（存根联/被检单位联/复查联），带整改前水印照片与防伪二维码")
                .font(.system(size: 12))
                .foregroundStyle(CSToken.text2)
                .multilineTextAlignment(.center)
            ShareLink(item: file.url) {
                Label("分享", systemImage: "square.and.arrow.up")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(
                        CSToken.accent,
                        in: RoundedRectangle(cornerRadius: CSToken.cardRadius, style: .continuous)
                    )
            }
            .buttonStyle(.pressScale)
            Button {
                dismiss()
            } label: {
                Text("完成")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(CSToken.text)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .materialCard()
            }
            .buttonStyle(.pressScale)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
        .background(CSToken.bg.ignoresSafeArea())
        .presentationDetents([.medium])
        .onDisappear {
            // 关闭即清临时目录（与导出弹层同一卫生习惯）。
            try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent())
        }
    }
}

// MARK: - 整改后照片挂接

/// 整改后照片选择：上半屏按配对口径推荐，下半屏列「整改后」栏目全部记录。
struct AfterPhotoPickerSheet: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    let hazard: Hazard

    private enum Mode: String, CaseIterable, Identifiable {
        case suggestions, category
        var id: String { rawValue }
        var title: String {
            switch self {
            case .suggestions: "推荐"
            case .category: "整改后栏目"
            }
        }
    }

    @State private var mode: Mode = .suggestions
    @Query(
        filter: #Predicate<Capture> { $0.deletedAt == nil },
        sort: [SortDescriptor(\Capture.capturedAt, order: .reverse)]
    ) private var captures: [Capture]

    var body: some View {
        NavigationStack {
            List {
                Picker("来源", selection: $mode) {
                    ForEach(Mode.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)

                switch mode {
                case .suggestions: suggestionRows
                case .category: categoryRows
                }
                hintRow
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(CSToken.bg.ignoresSafeArea())
            .navigationTitle("挂接整改后照片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    /// 配对口径推荐（HazardPairing：时间序门槛 + 同检查项/同分包计分）。
    @ViewBuilder
    private var suggestionRows: some View {
        let suggestions = HazardPairing.scoredSuggestions(for: hazard, candidates: captures)
        if suggestions.isEmpty {
            Text("暂无符合「时间序 + 同检查项/同分包」的记录；可切「整改后栏目」手动挑。")
                .font(.footnote)
                .foregroundStyle(CSToken.text2)
                .listRowBackground(Color.clear)
        } else {
            ForEach(suggestions, id: \.capture.id) { suggestion in
                row(suggestion.capture) {
                    HStack(spacing: 6) {
                        if suggestion.matchedItem {
                            tagChip("同检查项", color: CSToken.accent)
                        }
                        if suggestion.matchedSubcontractor {
                            tagChip("同分包", color: CSToken.success)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var categoryRows: some View {
        let rectifyAfter = captures.filter {
            $0.categoryId == BuiltInCategory.rectifyAfter.rawValue && $0.capturedAt >= hazard.createdAt
        }
        if rectifyAfter.isEmpty {
            Text("「整改后」栏目暂无签发之后拍摄的记录。")
                .font(.footnote)
                .foregroundStyle(CSToken.text2)
                .listRowBackground(Color.clear)
        } else {
            ForEach(rectifyAfter, id: \.id) { capture in
                row(capture) { EmptyView() }
            }
        }
    }

    private func row(_ capture: Capture, @ViewBuilder badges: () -> some View) -> some View {
        Button {
            attach(capture)
        } label: {
            HStack(spacing: 10) {
                if let photo = capture.photos.first, let image = env.images.thumbnail(for: photo) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 52, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(capture.itemName.isEmpty ? CategoryDisplay.name(for: capture.categoryId) : capture.itemName)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(CSToken.text)
                        .lineLimit(1)
                    Text("\(env.projectName(for: capture)) · \(CSFormat.timestamp(capture.capturedAt))")
                        .font(.system(size: 11))
                        .foregroundStyle(CSToken.text2)
                        .lineLimit(1)
                    badges()
                }
                Spacer(minLength: 6)
                if capture.hazardAfter?.id == hazard.id {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(CSToken.success)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressScale)
    }

    private var hintRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("没有合适的照片？去相机用「整改后」栏目补拍，再回本页挂接。复查销号建议至少挂一张整改后证据。")
            Button {
                env.beginHazardShoot(
                    hazardId: hazard.id,
                    itemName: hazard.content,
                    subcontractorID: hazard.subcontractor?.id
                )
                dismiss()
            } label: {
                Label("去相机补拍（拍完自动挂接本单）", systemImage: "camera")
            }
            .font(.footnote)
            .tint(CSToken.accent)
        }
        .font(.footnote)
        .foregroundStyle(CSToken.text2)
        .listRowBackground(Color.clear)
    }

    private func tagChip(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
    }

    /// 挂接（幂等）：同一张可以换挂别的单——这里只允许挂到本单，取消挂接走照片条长按。
    private func attach(_ capture: Capture) {
        guard capture.hazardAfter?.id != hazard.id else { return }
        capture.hazardAfter = hazard
        env.save()
    }
}
