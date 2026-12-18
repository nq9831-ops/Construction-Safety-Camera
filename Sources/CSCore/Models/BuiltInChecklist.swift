import Foundation

/// 内置检查项词库：新用户装机即用，不必手打每个检查项。
///
/// 内容按九栏目组织（`BuiltInCategory.rawValue`），顺序即展示顺序。
/// 只在 `ChecklistSeeder.seed(in:)` 里消费——词条落库后与版本内容解耦，
/// 用户可增删自己的词条，内置词条每次启动按「栏目 + 名称」幂等补种。
public enum BuiltInChecklist {

    public static let items: [(categoryId: String, names: [String])] = [
        (categoryId: BuiltInCategory.dailyPatrol.rawValue, names: [
            "个人防护用品佩戴情况",
            "临边洞口防护",
            "脚手架及剪刀撑",
            "施工用电及配电箱",
            "材料堆放及文明施工",
            "消防器材配置",
            "机械设备防护装置",
            "基坑支护及降水",
        ]),
        (categoryId: BuiltInCategory.hazard.rawValue, names: [
            "高处作业未系安全带",
            "临边防护缺失",
            "洞口盖板缺失",
            "电线私拉乱接",
            "配电箱未上锁",
            "脚手架连墙件缺失",
            "动火作业无看护",
            "基坑边坡裂缝",
            "材料堆放过高",
            "通道占用堵塞",
        ]),
        (categoryId: BuiltInCategory.rectifyBefore.rawValue, names: [
            "隐患整改前现状",
            "防护设施整改前",
            "临时用电整改前",
            "脚手架整改前",
            "消防隐患整改前",
            "材料堆场整改前",
        ]),
        (categoryId: BuiltInCategory.rectifyAfter.rawValue, names: [
            "隐患整改后复核",
            "防护设施整改后",
            "临时用电整改后",
            "脚手架整改后",
            "消防隐患整改后",
            "材料堆场整改后",
        ]),
        (categoryId: BuiltInCategory.preShiftBriefing.rawValue, names: [
            "班前安全教育交底",
            "高处作业交底",
            "动火作业交底",
            "临时用电交底",
            "机械设备操作交底",
            "防汛防台交底",
        ]),
        (categoryId: BuiltInCategory.specialEquipment.rawValue, names: [
            "塔吊限位及钢丝绳",
            "施工升降机限位",
            "吊篮安全锁",
            "电梯井口防护",
            "特种作业人员证件",
            "机械设备验收",
        ]),
        (categoryId: BuiltInCategory.edgeOpening.rawValue, names: [
            "楼层临边防护",
            "电梯井口防护",
            "预留洞口盖板",
            "基坑周边防护",
            "楼梯口防护",
            "屋面周边防护",
        ]),
        (categoryId: BuiltInCategory.fireHotWork.rawValue, names: [
            "动火作业审批及看护",
            "灭火器配置",
            "消防通道畅通",
            "易燃材料存放",
            "临时消防设施",
            "宿舍及食堂用电",
        ]),
        (categoryId: BuiltInCategory.civilizedConstruction.rawValue, names: [
            "现场围挡及大门",
            "道路硬化及洒水降尘",
            "垃圾分类及清运",
            "材料堆放标识",
            "生活区卫生",
            "噪声及扬尘控制",
        ]),
    ]
}
