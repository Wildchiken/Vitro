import Foundation

extension HistoryArchive {
    /// CRC-32 (IEEE 802.3, reflected polynomial 0xEDB88320) as used by ZIP, slicing-by-8.
    /// Own table implementation; incremental via `update`.
    struct CRC32 {
        private(set) var state: UInt32 = 0xFFFF_FFFF

        var value: UInt32 { state ^ 0xFFFF_FFFF }

        /// 8 × 256 lookup tables; table 0 is the classic byte-at-a-time table.
        private static let tables: [UInt32] = {
            var tables = [UInt32](repeating: 0, count: 8 * 256)
            for value in 0 ..< 256 {
                var crc = UInt32(value)
                for _ in 0 ..< 8 {
                    crc = (crc >> 1) ^ ((crc & 1) != 0 ? 0xEDB8_8320 : 0)
                }
                tables[value] = crc
            }
            for value in 0 ..< 256 {
                var crc = tables[value]
                for slice in 1 ..< 8 {
                    crc = (crc >> 8) ^ tables[Int(crc & 0xFF)]
                    tables[slice * 256 + value] = crc
                }
            }
            return tables
        }()

        mutating func update(_ bytes: UnsafeRawBufferPointer) {
            guard var pointer = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self), bytes.count > 0 else { return }
            var remaining = bytes.count
            var crc = state
            Self.tables.withUnsafeBufferPointer { table in
                let t = table.baseAddress!
                while remaining >= 8 {
                    let low = crc ^ (UInt32(pointer[0]) | UInt32(pointer[1]) << 8
                        | UInt32(pointer[2]) << 16 | UInt32(pointer[3]) << 24)
                    let high = UInt32(pointer[4]) | UInt32(pointer[5]) << 8
                        | UInt32(pointer[6]) << 16 | UInt32(pointer[7]) << 24
                    crc = t[7 * 256 + Int(low & 0xFF)]
                        ^ t[6 * 256 + Int((low >> 8) & 0xFF)]
                        ^ t[5 * 256 + Int((low >> 16) & 0xFF)]
                        ^ t[4 * 256 + Int(low >> 24)]
                        ^ t[3 * 256 + Int(high & 0xFF)]
                        ^ t[2 * 256 + Int((high >> 8) & 0xFF)]
                        ^ t[1 * 256 + Int((high >> 16) & 0xFF)]
                        ^ t[Int(high >> 24)]
                    pointer += 8
                    remaining -= 8
                }
                while remaining > 0 {
                    crc = (crc >> 8) ^ t[Int((crc ^ UInt32(pointer.pointee)) & 0xFF)]
                    pointer += 1
                    remaining -= 1
                }
            }
            state = crc
        }

        mutating func update(_ data: Data) {
            data.withUnsafeBytes { update($0) }
        }

        static func checksum(_ data: Data) -> UInt32 {
            var crc = CRC32()
            crc.update(data)
            return crc.value
        }
    }
}
