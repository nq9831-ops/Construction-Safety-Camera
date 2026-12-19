import Foundation
import SwiftData

/// 校验说明页的逐条清单行。
public struct EvidenceVerificationRow: Equatable, Sendable {
    public enum Segment: String, Sendable {
        case legacy
        case incremental
    }

    public var segment: Segment
    /// 段内序号：存量段按 captureId 升序从 1 起；增量段为链序号。
    public var sequence: Int
    public var captureId: String
    public var capturedAt: Date?
    public var itemName: String?
    public var mediaHash: String
    /// 增量段链哈希；存量段为 nil（只计入锚点）。
    public var chainHash: String?

    public init(
        segment: Segment,
        sequence: Int,
        captureId: String,
        capturedAt: Date? = nil,
        itemName: String? = nil,
        mediaHash: String,
        chainHash: String? = nil
    ) {
        self.segment = segment
        self.sequence = sequence
        self.captureId = captureId
        self.capturedAt = capturedAt
        self.itemName = itemName
        self.mediaHash = mediaHash
        self.chainHash = chainHash
    }
}

/// 自包含 HTML 校验说明页生成器（随导出包分发，验收方不装 App 可验）。
///
/// 页面包含：算法与字节拼接规范、存量锚点、链头、复算步骤与 Python 参考脚本、
/// 逐条 `capture → 媒体哈希 → 链哈希` 清单；内联样式并带打印样式，无任何外部资源。
///
/// 大库策略：默认最多列 `defaultMaxRows` 行（可通过 `Options.maxRows` 调整），
/// 超出时只列前 N 行并明确标注截断与完整清单位置，避免 HTML 随记录数无限膨胀。
public struct EvidenceVerificationPageBuilder {

    /// 导出包内校验说明页的文件名。
    public static let fileName = "校验说明.html"
    /// 默认最多列出的清单行数（大库体积保护）。
    public static let defaultMaxRows = 500

    public struct Options: Equatable, Sendable {
        public var maxRows: Int
        public var generatedAt: Date
        public var appVersion: String?

        public init(
            maxRows: Int = EvidenceVerificationPageBuilder.defaultMaxRows,
            generatedAt: Date = .now,
            appVersion: String? = nil
        ) {
            self.maxRows = maxRows
            self.generatedAt = generatedAt
            self.appVersion = appVersion
        }
    }

    /// 由链状态与库内记录拼出逐条清单（存量按 id 升序，增量按链序）。
    @MainActor
    public static func rows(
        state: EvidenceChainState,
        captures: [Capture]
    ) -> [EvidenceVerificationRow] {
        var captureById: [String: Capture] = [:]
        for capture in captures {
            captureById[capture.id] = capture
        }
        var result: [EvidenceVerificationRow] = []
        for (offset, record) in EvidenceChainHasher.sortedById(state.anchorRecords).enumerated() {
            let capture = captureById[record.captureId]
            result.append(
                EvidenceVerificationRow(
                    segment: .legacy,
                    sequence: offset + 1,
                    captureId: record.captureId,
                    capturedAt: capture?.capturedAt,
                    itemName: capture?.itemName,
                    mediaHash: record.mediaHash,
                    chainHash: nil
                )
            )
        }
        for entry in state.entries {
            let capture = captureById[entry.captureId]
            result.append(
                EvidenceVerificationRow(
                    segment: .incremental,
                    sequence: entry.sequence,
                    captureId: entry.captureId,
                    capturedAt: capture?.capturedAt,
                    itemName: capture?.itemName,
                    mediaHash: entry.mediaHash,
                    chainHash: entry.chainHash
                )
            )
        }
        return result
    }

    /// 生成 HTML 字符串。
    ///
    /// - Parameter rows: 为 nil 时按链状态自身明细生成（无拍摄时间/检查项元数据）。
    public static func buildHTML(
        state: EvidenceChainState,
        rows: [EvidenceVerificationRow]? = nil,
        options: Options = Options()
    ) -> String {
        let allRows: [EvidenceVerificationRow]
        if let rows {
            allRows = rows
        } else {
            var generated: [EvidenceVerificationRow] = []
            for (offset, record) in EvidenceChainHasher.sortedById(state.anchorRecords).enumerated() {
                generated.append(
                    EvidenceVerificationRow(
                        segment: .legacy,
                        sequence: offset + 1,
                        captureId: record.captureId,
                        mediaHash: record.mediaHash,
                        chainHash: nil
                    )
                )
            }
            for entry in state.entries {
                generated.append(
                    EvidenceVerificationRow(
                        segment: .incremental,
                        sequence: entry.sequence,
                        captureId: entry.captureId,
                        mediaHash: entry.mediaHash,
                        chainHash: entry.chainHash
                    )
                )
            }
            allRows = generated
        }

        let limit = max(0, options.maxRows)
        let displayed = Array(allRows.prefix(limit))
        let truncated = allRows.count > displayed.count
        let generatedText = iso8601(options.generatedAt)

        var html = """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>证据链校验说明</title>
        <style>
        :root { color-scheme: light dark; }
        * { box-sizing: border-box; }
        body { margin: 0 auto; padding: 28px 20px 48px; max-width: 1020px;
          font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", "Helvetica Neue", Arial, sans-serif;
          font-size: 14px; line-height: 1.65; color: #1c1c1e; background: #ffffff; }
        h1 { font-size: 24px; margin: 0 0 6px; }
        h2 { font-size: 17px; margin: 28px 0 10px; padding-bottom: 6px; border-bottom: 1px solid #d1d1d6; }
        p { margin: 6px 0; }
        .meta { color: #636366; font-size: 12px; }
        table { width: 100%; border-collapse: collapse; margin: 10px 0; }
        th, td { border: 1px solid #d1d1d6; padding: 6px 8px; text-align: left; vertical-align: top; }
        th { background: #f2f2f7; font-weight: 600; }
        .summary th { width: 170px; white-space: nowrap; }
        code, .hash { font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
          font-size: 11.5px; word-break: break-all; overflow-wrap: anywhere; }
        .hash { display: inline-block; padding: 1px 4px; background: #f2f2f7; border-radius: 4px; }
        pre { background: #f2f2f7; padding: 12px; border-radius: 8px; overflow-x: auto;
          font-size: 12px; line-height: 1.5; }
        pre code { font-size: 12px; }
        ol { padding-left: 22px; }
        li { margin: 6px 0; }
        .note { color: #636366; font-size: 12px; }
        .truncated { margin: 10px 0; padding: 10px 12px; border: 1px solid #ffb340;
          background: #fff7e6; border-radius: 8px; font-size: 12.5px; }
        .ledger th:nth-child(1), .ledger td:nth-child(1) { width: 86px; white-space: nowrap; }
        .ledger th:nth-child(2), .ledger td:nth-child(2) { width: 44px; text-align: right; }
        .ledger th:nth-child(3), .ledger td:nth-child(3) { width: 150px; }
        .ledger th:nth-child(4), .ledger td:nth-child(4) { width: 128px; white-space: nowrap; }
        .ledger th:nth-child(5), .ledger td:nth-child(5) { width: 110px; }
        .ledger td { font-size: 12px; }
        .ledger td .hash { background: transparent; padding: 0; }
        @media print {
          body { max-width: none; padding: 0; font-size: 11px; }
          h2 { break-after: avoid; }
          table { font-size: 10px; }
          thead { display: table-header-group; }
          tr { break-inside: avoid; }
          .truncated { border-color: #8e8e93; background: transparent; }
        }
        </style>
        </head>
        <body>
        <h1>证据链校验说明</h1>
        <p class="meta">生成时间（UTC）：\(escape(generatedText))\(options.appVersion.map { " · 版本 \(escape($0))" } ?? "")</p>
        <p>本页随导出包生成，记录哈希链的算法、存量锚点、链头与逐条明细。验收方无需安装 App，按下列步骤即可独立复算校验。</p>

        <h2>一、链摘要</h2>
        <table class="summary">
        <tr><th>算法</th><td><code>\(escape(state.algorithm))</code>（SHA-256，输出 64 位小写十六进制）</td></tr>
        <tr><th>链公式</th><td><code>\(escape(EvidenceChainHasher.formulaText))</code>，其中 H(0) = 存量锚点</td></tr>
        <tr><th>字节拼接规范</th><td>所有操作数均为 64 位小写 hex 的 ASCII 字节串（每个 64 字节），直接拼接、无分隔符；对拼接结果算 SHA-256 并取小写 hex。</td></tr>
        <tr><th>存量锚点（anchor）</th><td><span class="hash" id="chain-anchor">\(escape(state.anchor))</span></td></tr>
        <tr><th>链头（head）</th><td><span class="hash" id="chain-head">\(escape(state.head))</span></td></tr>
        <tr><th>记录总数</th><td>\(state.totalCount) 条（存量锚点段 \(state.legacyCount) 条 + 增量链段 \(state.incrementalCount) 条）</td></tr>
        <tr><th>空库锚点</th><td><code>\(escape(EvidenceChainHasher.emptyAnchor))</code>（SHA-256 空字节；无存量记录时使用）</td></tr>
        </table>

        <h2>二、复算方法</h2>
        <ol>
        <li><strong>计算媒体哈希</strong>：对每条记录的原始媒体文件（照片原图 / 视频源文件，<strong>明文字节</strong>）计算 SHA-256，输出 64 位小写 hex，即下表「媒体哈希」。命令行示例：<code>shasum -a 256 &lt;文件&gt;</code>（macOS / Linux）或 <code>certutil -hashfile &lt;文件&gt; SHA256</code>（Windows）。备份包内的媒体是 AES-GCM 密文，需先解密再复算；App 库内对应 <code>Photo.originalHash</code>。</li>
        <li><strong>复算存量锚点</strong>：把下表「存量锚点段」各行的媒体哈希按 <strong>captureId 升序（UTF-8 字节序）</strong>直接拼接（无分隔符、小写 hex ASCII），对拼接后的字节串计算 SHA-256，应等于「存量锚点」。无存量记录时，锚点为 SHA-256(空字节) = <code>\(escape(EvidenceChainHasher.emptyAnchor))</code>。</li>
        <li><strong>续算增量链</strong>：以存量锚点为 H(0)，按「增量链段」序号 1、2、… 依次计算 <code>H(n) = SHA-256( ASCII(mediaHash_n) || ASCII(H(n-1)) )</code>，结果取小写 hex。每行「链哈希」应等于对应 H(n)，最后一行即链头；无增量记录时链头等于存量锚点。</li>
        <li><strong>核对结论</strong>：本页链头、存量锚点、记录总数与备份包 <code>manifest.json</code> 的 <code>evidenceChain</code>（algorithm / anchor / head / count）一致，且逐行复算一致，即链完整、未被篡改。</li>
        </ol>
        <pre><code>import hashlib

        def sha256_hex(data: bytes) -> str:
            return hashlib.sha256(data).hexdigest()

        # 1) 存量锚点：legacy 为 (captureId, mediaHash) 列表，按 captureId 的 UTF-8 字节序升序
        legacy.sort(key=lambda item: item[0].encode("utf-8"))
        anchor = sha256_hex("".join(media_hash for _, media_hash in legacy).encode("ascii"))

        # 2) 增量链：incremental 为按序号排列的 mediaHash 列表
        h = anchor
        for media_hash in incremental:
            h = sha256_hex((media_hash + h).encode("ascii"))

        assert anchor == "\(escape(state.anchor))"
        assert h == "\(escape(state.head))"
        </code></pre>

        <h2>三、逐条清单</h2>
        <p class="note">存量锚点段只把媒体哈希计入锚点；增量链段逐条给出前序哈希（previousHash）与链哈希。以下共列出 \(displayed.count) / \(allRows.count) 条。</p>
        """

        if truncated {
            html += """

        <p class="truncated" id="ledger-truncated">大库体积保护：共 \(allRows.count) 条记录，本页仅列出前 \(displayed.count) 条。其余记录可按上节公式与库内 <code>Photo.originalHash</code> 复算；完整逐条明细见 App 内证据链状态文件（<code>\(escape(EvidenceChainService.stateRelPath))</code>）及备份包 <code>manifest.json</code> 的 <code>evidenceChain</code> 摘要。</p>
        """
        }

        html += """

        <table class="ledger">
        <thead>
        <tr><th>段</th><th>序号</th><th>记录 ID</th><th>拍摄时间（UTC）</th><th>检查项</th><th>媒体哈希（mediaHash）</th><th>链哈希（H(n)）</th></tr>
        </thead>
        <tbody>
        """

        for row in displayed {
            let segmentLabel = row.segment == .legacy ? "存量锚点段" : "增量链段"
            let captured = row.capturedAt.map { iso8601($0) } ?? "—"
            let item = row.itemName.flatMap { $0.isEmpty ? nil : $0 } ?? "—"
            let chainText: String
            if let chainHash = row.chainHash, !chainHash.isEmpty {
                chainText = "<span class=\"hash\">\(escape(chainHash))</span>"
            } else {
                chainText = "—（计入锚点）"
            }
            html += """

            <tr data-segment="\(row.segment.rawValue)" data-capture-id="\(escape(row.captureId))"><td>\(segmentLabel)</td><td>\(row.sequence)</td><td><code>\(escape(row.captureId))</code></td><td>\(escape(captured))</td><td>\(escape(item))</td><td><span class="hash">\(escape(row.mediaHash.isEmpty ? "—" : row.mediaHash))</span></td><td>\(chainText)</td></tr>
            """
        }

        html += """

        </tbody>
        </table>
        <p class="note">说明：哈希链证明链内数据的一致性与先后关系；如启用可信时间戳（RFC 3161），第三方时间背书以对应时间戳回执为准。本页为离线自证材料，不构成司法鉴定意见。</p>
        </body>
        </html>
        """
        return html
    }

    /// 生成 UTF-8 字节（直接写入导出包）。
    public static func buildHTMLData(
        state: EvidenceChainState,
        rows: [EvidenceVerificationRow]? = nil,
        options: Options = Options()
    ) -> Data {
        Data(buildHTML(state: state, rows: rows, options: options).utf8)
    }

    // MARK: - 辅助

    private static func escape(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        for character in text {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "'": result += "&#39;"
            default: result.append(character)
            }
        }
        return result
    }

    private static func iso8601(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }
}
