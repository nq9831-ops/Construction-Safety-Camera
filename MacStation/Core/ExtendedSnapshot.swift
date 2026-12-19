import CSCore
import Foundation

// MARK: - 快照扩展字段（宽容读取桥）

/// 库快照里**批次 A 之后**才有的关联字段的宽容读取视图。
///
/// 背景：`LibraryPayload` 目前仍是 12 实体的 v1 形态（不含分包商/隐患/
/// 记录的责任单位字段），管理台又不允许改 CSCore——但台账要能挂「隐患」列、
/// 周报要能挂「分包商」列。这里用**宽容解码**直接从 library.enc 的明文 JSON
/// 里摘取这些增量键：
///
/// - 拍摄端尚没有这些字段（现状）→ 解出来是空视图，界面按「有则显」降级为「—」；
/// - 拍摄端以 v1 形态**追加**可选字段（JSON 新增多余键不影响 v1 解码）→
///   管理台零改动自动点亮；
/// - 若拍摄端把 schema 升到 v2（`LibraryPayload.decode` 会拒绝非 1 的版本），
///   管理台需要随之更新——这是唯一需要跟进的场景（见最终报告交接）。
///
/// 所有键都按 Swift 默认命名（`subcontractorID`/`statusRaw`…）读取，
/// 并对隐患↔记录的关联键做了多候选兼容（`beforeCaptureIds`/`beforeCaptures`）。
/// 任何一段读不到就是空值，绝不抛错、绝不编造。
struct ExtendedSnapshot: Equatable, Sendable {

    /// 记录的责任单位 id（按记录 id 索引）。
    var subcontractorByCapture: [String: String] = [:]
    /// 分包商 id → 名称。
    var subcontractorNames: [String: String] = [:]
    /// 记录 id → 关联隐患（编号 + 状态）。
    var hazardsByCapture: [String: [HazardRef]] = [:]

    /// 一条关联隐患的展示要素。
    struct HazardRef: Equatable, Sendable {
        let number: String
        let status: String
    }

    /// 没有任何扩展数据的空视图（现状包都是它）。
    var isEmpty: Bool {
        subcontractorByCapture.isEmpty && subcontractorNames.isEmpty && hazardsByCapture.isEmpty
    }

    // MARK: 解码（宽容）

    /// 从 library.enc 明文 JSON 解出扩展视图。整段失败按空视图处理——
    /// 扩展字段缺失不是错误，是现状。
    static func decode(fromPlain plain: Data) -> ExtendedSnapshot {
        guard !plain.isEmpty,
              let wire = try? JSONDecoder().decode(Wire.self, from: plain)
        else { return ExtendedSnapshot() }
        var view = ExtendedSnapshot()
        for sub in wire.subcontractors ?? [] where !sub.id.isEmpty {
            view.subcontractorNames[sub.id] = sub.name
        }
        for capture in wire.captures ?? [] {
            if let subID = capture.subcontractorID, !subID.isEmpty {
                view.subcontractorByCapture[capture.id] = subID
            }
        }
        for hazard in wire.hazards ?? [] where !hazard.number.isEmpty {
            let ref = HazardRef(number: hazard.number, status: hazard.statusRaw ?? "")
            for captureID in hazard.beforeCaptureIds + hazard.afterCaptureIds {
                view.hazardsByCapture[captureID, default: []].append(ref)
            }
        }
        return view
    }

    // MARK: 线格式（宽容：字段全可选，缺失即空）

    private struct Wire: Decodable {
        var captures: [CaptureWire]?
        var subcontractors: [SubcontractorWire]?
        var hazards: [HazardWire]?
    }

    private struct CaptureWire: Decodable {
        var id: String
        var subcontractorID: String?
    }

    private struct SubcontractorWire: Decodable {
        var id: String
        var name: String
        var statusRaw: String?
    }

    /// 隐患↔记录的关联键在 DTO 形态落定前有多个候选名，逐个试。
    private struct HazardWire: Decodable {
        var id: String
        var number: String
        var statusRaw: String?
        var beforeCaptureIds: [String]
        var afterCaptureIds: [String]

        private enum CodingKeys: String, CodingKey {
            case id, number, statusRaw
            case beforeCaptureIds, afterCaptureIds
            case beforeCaptures, afterCaptures
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            number = try container.decodeIfPresent(String.self, forKey: .number) ?? ""
            statusRaw = try container.decodeIfPresent(String.self, forKey: .statusRaw)
            beforeCaptureIds = try container.decodeIfPresent([String].self, forKey: .beforeCaptureIds)
                ?? container.decodeIfPresent([String].self, forKey: .beforeCaptures)
                ?? []
            afterCaptureIds = try container.decodeIfPresent([String].self, forKey: .afterCaptureIds)
                ?? container.decodeIfPresent([String].self, forKey: .afterCaptures)
                ?? []
        }
    }
}
