import Foundation

/// 水印模板：一套可一键套用的「样式 + 字段顺序」预设。
///
/// 为什么不复用 SwiftData 里的 `Template` / `WatermarkRule`：那两个实体是
/// **按栏目挂载**的规则引擎（一个栏目一套规则、随栏目级联删除），而这里要的是
/// 用户在设置页随手切换的**全局风格**。两者生命周期不同，硬塞进一个表会让
/// 「改模板」意外改动某个栏目的取证规则。
///
/// 模板本身是纯值：`style` 落进 `UserProfile.watermarkStyleJSON`，
/// `fieldOrder` 落进 `UserProfile.watermarkFieldKeys`，都与手动调出来的配置
/// 走同一条持久化路径——模板只是「一键填好这两个格子」。
public struct WatermarkTemplate: Sendable, Equatable, Identifiable {

    /// 稳定标识。用固定字符串而不是 UUID：内置模板要在多次启动之间保持不变，
    /// 否则「上次选了哪个模板」记不住。
    public let id: String
    public let name: String
    /// 一句话说明，给选择面板做副标题。
    public let summary: String
    public let style: WatermarkStyle
    /// 字段顺序；`nil` = 用 `WatermarkFieldCatalog` 的全量默认顺序。
    public let fieldOrder: [String]?

    public init(
        id: String,
        name: String,
        summary: String,
        style: WatermarkStyle,
        fieldOrder: [String]? = nil
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.style = style
        self.fieldOrder = fieldOrder
    }

    /// 把模板套到版式上（保留版式里的画幅相关中间量）。
    public func applied(to layout: WatermarkLayout) -> WatermarkLayout {
        var result = style.applied(to: layout)
        // 字段顺序也一起换：模板的意义就是「一次把样子和内容都设好」。
        result.fieldOrder = fieldOrder
        return result
    }
}

// MARK: - 内置模板

public extension WatermarkTemplate {

    /// 内置模板。顺序即选择面板的展示顺序。
    ///
    /// 取值理由：
    /// - **标准**：出厂默认，七字段全量、左下、中黑底衬。不选模板时就是它。
    /// - **简洁**：只留时间/工程/检查项/拍摄人。适合画面本身信息量大的场景
    ///   （比如已经在拍铭牌、焊缝），水印再铺七行会把重点压掉。
    /// - **取证强化**：全字段 + 更大字号 + 更实的底衬。打印进 PDF 报告时用，
    ///   弱光或复印后仍读得清。
    /// - **顶部条**：把水印挪到画面顶部。工地常把主体放在下半部（地面、基坑），
    ///   底部水印会正好压住最关键的区域。
    static let builtIn: [WatermarkTemplate] = [
        WatermarkTemplate(
            id: "standard",
            name: "标准",
            summary: "七项全字段，左下角",
            style: WatermarkStyle(
                fontScale: WatermarkLayout.defaultFontScale,
                textColorHex: WatermarkLayout.defaultTextColorHex,
                backdropOpacity: WatermarkLayout.defaultBackdropOpacity,
                extraLines: [],
                position: .bottom
            ),
            fieldOrder: nil
        ),
        WatermarkTemplate(
            id: "concise",
            name: "简洁",
            summary: "只留时间、工程、检查项、拍摄人",
            style: WatermarkStyle(
                fontScale: 1.1,
                textColorHex: WatermarkLayout.defaultTextColorHex,
                backdropOpacity: 0.45,
                extraLines: [],
                position: .bottom
            ),
            fieldOrder: ["时间", "工程", "检查项", "拍摄人"]
        ),
        WatermarkTemplate(
            id: "forensic",
            name: "取证强化",
            summary: "全字段，字号放大，底衬更实——打印用",
            style: WatermarkStyle(
                fontScale: 1.4,
                textColorHex: WatermarkLayout.defaultTextColorHex,
                backdropOpacity: 0.78,
                extraLines: [],
                position: .bottom
            ),
            fieldOrder: nil
        ),
        WatermarkTemplate(
            id: "topBar",
            name: "顶部条",
            summary: "水印移到画面顶部，不压主体",
            style: WatermarkStyle(
                fontScale: WatermarkLayout.defaultFontScale,
                textColorHex: WatermarkLayout.defaultTextColorHex,
                backdropOpacity: WatermarkLayout.defaultBackdropOpacity,
                extraLines: [],
                position: .top
            ),
            fieldOrder: nil
        ),
    ]

    /// 按 id 找模板。找不到返回 `nil`——调用方据此退回「不套模板」。
    static func template(id: String) -> WatermarkTemplate? {
        builtIn.first { $0.id == id }
    }
}
