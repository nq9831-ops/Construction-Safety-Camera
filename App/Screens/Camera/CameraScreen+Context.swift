import SwiftUI
import CSCore

// MARK: - CameraScreen 的拍摄信息 / 草稿组装 / 生命周期与上下文缓存

extension CameraScreen {
    // MARK: - 拍摄信息（需求 3–6）
    //
    // 检查项、栏目、工程、地点统一收进「拍摄信息」胶囊与它的编辑面板
    // （`CameraContextPill` / `CameraContextSheet`），画面上方不再常驻大卡片。

    /// 当前栏目的常用检查项名称（内置在前、自定义在后），编辑面板最多展示 10 个。
    /// 读 `checklistRevision`：增删词条靠 bump 计数驱动这一行立即重算。
    var itemSuggestionNames: [String] {
        _ = env.checklistRevision
        return env.checklistItems(categoryId: categoryId).map(\.name)
    }

    /// 同上，但带着完整词条对象——拍摄信息面板用它找到当前检查项配置的排查范围/
    /// 内容/方法/频次（853号令第15条），显示只读说明行。
    var itemSuggestionItems: [ChecklistItem] {
        _ = env.checklistRevision
        return env.checklistItems(categoryId: categoryId)
    }

    /// 已输入的检查项不在本栏目词库里 → 可以「存为常用」。
    var canSaveItemAsCommon: Bool {
        let trimmed = itemName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return !itemSuggestionNames.contains(trimmed)
    }

    func saveItemAsCommon() {
        let trimmed = itemName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard env.addCustomChecklistItem(name: trimmed, categoryId: categoryId) else { return }
        triggerHaptic()
    }

    var itemDisplayValue: String {
        let trimmed = itemName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        // 未填态是「先拍后补」的灰字占位，不是错误；只有必填开关打开才是错误态
        return itemMissingRequired ? "点击填写后才能拍摄" : "现场填写或拍后补录"
    }
    // MARK: - 草稿（需求 24）

    /// 快门时刻冻结的拍摄上下文。坐标 / 地址 / 天气 / 瓦片全部来自缓存，不等网络。
    func makeDraft(capturedAt: Date, isArchived: Bool) -> CaptureDraft {
        let project = env.currentProject
        let site = env.currentSite
        return CaptureDraft(
            categoryId: categoryId,
            itemName: itemName.trimmingCharacters(in: .whitespacesAndNewlines),
            projectId: project?.id,
            siteId: site?.id,
            projectName: project?.name ?? "",
            siteName: site?.name ?? "",
            capturedAt: capturedAt,
            lat: context.lat,
            lng: context.lng,
            address: context.address,
            altitude: context.altitude,
            heading: context.heading,
            weatherText: context.weatherText,
            locationAccuracy: context.accuracy,
            mapTile: context.mapTile,
            inspectorName: profile.inspectorName,
            isArchived: isArchived,
            hazardId: env.pendingHazardShoot?.hazardId
        )
    }

    /// 预览水印用的「活」草稿：时间行每秒走一次可信时间，其余与真实快门同一组装函数。
    var previewDraft: CaptureDraft {
        makeDraft(capturedAt: clockNow, isArchived: true)
    }

    // MARK: - 生命周期与上下文缓存（需求 23 / 28）

    func handleLeave() {
        LocationProvider.shared.stop()
        // 未保存的录像直接丢弃，明文临时文件由系统清理任务兜底
        camera.cancelRecording()
        camera.stop()
        countdownTask?.cancel()
        countdownRemaining = nil
        focusDismissTask?.cancel()
        toastTask?.cancel()
        shutterPressCaptureId = nil
        discardedPressCaptures.removeAll()
        shutterHeldForRecording = false
        stopRecordingWhenStarted = false
        shutterPressing = false
    }

    /// 进页立即刷新一次，之后每 30 秒一轮。
    func contextLoop() async {
        await refreshContext()
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            await refreshContext()
        }
    }

    private func refreshContext() async {
        if let fix = await LocationProvider.shared.current(timeout: 5) {
            context.lat = fix.lat
            context.lng = fix.lng
            context.altitude = fix.altitude
            context.heading = fix.heading
            context.accuracy = fix.horizontalAccuracy
        }
        // 定位不可信时不刷新地址 / 天气 / 瓦片，保留上一轮缓存；水印层会如实降级
        guard context.hasLocation else { return }
        if let address = await GeocodeService.shared.address(lat: context.lat, lng: context.lng) {
            context.address = address
        }
        // 天气 / 瓦片只在用户打开对应开关时取——没开的字段烧进水印反而奇怪
        if profile.weatherEnabled,
           let weather = await WeatherService.shared.weatherText(lat: context.lat, lng: context.lng) {
            context.weatherText = weather
        }
        if profile.mapTileEnabled,
           let tile = await MapTileService.shared.tileData(lat: context.lat, lng: context.lng) {
            context.mapTile = tile
        }
    }

    func clockLoop() async {
        while !Task.isCancelled {
            clockNow = TimeSync.now()
            try? await Task.sleep(for: .seconds(1))
        }
    }
}


// MARK: - 隐患深链补拍（853号令整改闭环）

extension CameraScreen {
    /// 顶部黄条：正在为某隐患补拍整改后证据；点取消清空上下文。
    @ViewBuilder
    func hazardShootBanner(_ pending: HazardShootContext) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "link")
            Text("为隐患《\(pending.itemName)》补拍整改后证据 · 拍完自动挂接")
                .font(.system(size: 11))
                .lineLimit(1)
            Spacer()
            Button("取消") { env.endHazardShoot() }
                .font(.system(size: 11, weight: .semibold))
        }
        .foregroundStyle(.yellow)
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(.black.opacity(0.6), in: Capsule())
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 4)
        .onAppear { applyPendingHazardShoot(pending) }
        .zIndex(20)
    }

    /// 应用深链上下文：栏目切「整改后」、检查项预填隐患内容。
    func applyPendingHazardShoot(_ pending: HazardShootContext) {
        categoryId = BuiltInCategory.rectifyAfter.rawValue
        itemName = pending.itemName
    }
}
