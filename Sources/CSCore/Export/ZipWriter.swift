import Foundation

/// store-only zip 打包器（纯 Foundation，可在 macOS 上被 `swift test` 覆盖）。
///
/// 为什么不用第三方 zip 库：本项目约束「零第三方依赖」。
/// 为什么 store-only：打包对象是 JPEG/HEIC 成图，本身已是压缩数据，
/// 重新压一遍只费 CPU 不省空间。这是把一批取证图交给电脑端的最小实现。
///
/// 结构（PKWARE APPNOTE 6.3.x）：local file header + 数据 + central directory + EOCD。
/// 文件名按 UTF-8 写（flags bit 11），时间取 DOS 本地时区。
public enum ZipWriter {

    /// 打包。`entries` 为 (条目名, 字节)；条目名用 `/` 分隔，不带前导 `/`。
    /// - Parameter timestamp: DOS 时间来源，默认当前时间；测试传固定值做字节级断言。
    public static func zip(
        entries: [(name: String, data: Data)],
        timestamp: Date = .now
    ) -> Data {
        var table = crcTable()
        var out = Data()
        var central = Data()
        var count: UInt16 = 0

        for entry in entries {
            // central directory 要的是本条 local header 的**起始**偏移，
            // 必须在 append header 之前取值；取晚了会指向数据末尾，
            // 解压器按这个值找 local header 就会踩进数据区。
            let localOffset = UInt32(truncatingIfNeeded: out.count)
            let nameBytes = Array(entry.name.utf8)
            let crc = crc32(entry.data, table: table)
            let dosTime = dosTime(from: timestamp)
            let dosDate = dosDate(from: timestamp)

            // local file header
            var header = Data()
            header.appendLE(UInt32(0x04034b50))    // PK\x03\x04
            header.appendLE(UInt16(20))            // version needed: 2.0（store）
            header.appendLE(UInt16(0x0800))        // flags: bit11 = UTF-8 文件名
            header.appendLE(UInt16(0))             // method 0 = store
            header.appendLE(dosTime)
            header.appendLE(dosDate)
            header.appendLE(crc)
            header.appendLE(UInt32(truncatingIfNeeded: entry.data.count))
            header.appendLE(UInt32(truncatingIfNeeded: entry.data.count))
            header.appendLE(UInt16(nameBytes.count))
            header.appendLE(UInt16(0))             // extra len
            header.append(contentsOf: nameBytes)
            out.append(header)
            out.append(entry.data)

            // central directory entry
            var cd = Data()
            cd.appendLE(UInt32(0x02014b50))        // PK\x01\x02
            cd.appendLE(UInt16(20))                // version made by
            cd.appendLE(UInt16(20))                // version needed
            cd.appendLE(UInt16(0x0800))
            cd.appendLE(UInt16(0))
            cd.appendLE(dosTime)
            cd.appendLE(dosDate)
            cd.appendLE(crc)
            cd.appendLE(UInt32(truncatingIfNeeded: entry.data.count))
            cd.appendLE(UInt32(truncatingIfNeeded: entry.data.count))
            cd.appendLE(UInt16(nameBytes.count))
            cd.appendLE(UInt16(0))                 // extra len
            cd.appendLE(UInt16(0))                 // comment len
            cd.appendLE(UInt16(0))                 // disk number start
            cd.appendLE(UInt16(0))                 // internal attrs
            cd.appendLE(UInt32(0))                 // external attrs
            cd.appendLE(localOffset)  // local header offset
            cd.append(contentsOf: nameBytes)
            central.append(cd)
            count &+= 1
        }

        let centralOffset = UInt32(truncatingIfNeeded: out.count)
        out.append(central)

        // end of central directory
        var eocd = Data()
        eocd.appendLE(UInt32(0x06054b50))          // PK\x05\x06
        eocd.appendLE(UInt16(0))                   // current disk
        eocd.appendLE(UInt16(0))                   // central dir disk
        eocd.appendLE(count)
        eocd.appendLE(count)
        eocd.appendLE(UInt32(truncatingIfNeeded: central.count))
        eocd.appendLE(centralOffset)
        eocd.appendLE(UInt16(0))                   // comment len
        out.append(eocd)
        return out
    }

    /// CRC-32（ISO 3309，多项式 0xEDB88320 反射）。已知向量："123456789" → 0xCBF43926。
    public static func crc32(_ data: Data) -> UInt32 {
        crc32(data, table: crcTable())
    }

    private static func crc32(_ data: Data, table: [UInt32]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }

    private static func crcTable() -> [UInt32] {
        (0..<256).map { n -> UInt32 in
            var c: UInt32 = UInt32(n)
            for _ in 0..<8 {
                c = (c & 1) == 1 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
            }
            return c
        }
    }

    /// DOS 时间：5 位小时 | 6 位分 | 5 位秒/2。
    static func dosTime(from date: Date) -> UInt16 {
        let c = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
        let hour = UInt16(clamp(c.hour ?? 0, 0, 23))
        let minute = UInt16(clamp(c.minute ?? 0, 0, 59))
        let second = UInt16(clamp((c.second ?? 0) / 2, 0, 29))
        return (hour << 11) | (minute << 5) | second
    }

    /// DOS 日期：7 位（年-1980）| 4 位月 | 5 位日。1980 前钳到 1980-01-01。
    static func dosDate(from date: Date) -> UInt16 {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        let year = UInt16(clamp(c.year ?? 1980, 1980, 2107) - 1980)
        let month = UInt16(clamp(c.month ?? 1, 1, 12))
        let day = UInt16(clamp(c.day ?? 1, 1, 31))
        return (year << 9) | (month << 5) | day
    }

    private static func clamp(_ v: Int, _ lo: Int, _ hi: Int) -> Int {
        min(max(v, lo), hi)
    }
}

private extension Data {
    mutating func appendLE(_ v: UInt16) {
        append(UInt8(truncatingIfNeeded: v))
        append(UInt8(truncatingIfNeeded: v >> 8))
    }

    mutating func appendLE(_ v: UInt32) {
        append(UInt8(truncatingIfNeeded: v))
        append(UInt8(truncatingIfNeeded: v >> 8))
        append(UInt8(truncatingIfNeeded: v >> 16))
        append(UInt8(truncatingIfNeeded: v >> 24))
    }
}
