import Foundation

extension HistoryArchive {
    /// The archive would need ZIP64 fields (entry ≥ 4 GiB, archive ≥ 4 GiB or ≥ 65535 entries).
    struct ZipLimitError: Error {}
    /// Entry name violates the reader's path rules (the output must be importable again).
    struct ZipEntryError: Error {}

    /// Streaming ZIP32 writer (port of chat-demo `zipWriter.ts`): STORE only, CRC and sizes in the local
    /// header (no data descriptor), UTF-8 flag for non-ASCII names, fixed 1980-01-01 timestamps.
    /// Entries are written to disk as they are added; only the central directory stays in memory.
    final class ZipWriter {
        private static let zip64Size = 0xFFFF_FFFF
        private static let zip64Count = 0xFFFF
        /// DOS date for 1980-01-01, time 00:00.
        private static let dosDate: UInt16 = (0 << 9) | (1 << 5) | 1

        private let handle: FileHandle
        private var offset = 0
        private var central = Data()
        private var count = 0
        private var names = Set<String>()
        private var finished = false
        private var closed = false

        init(url: URL) throws {
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            handle = try FileHandle(forWritingTo: url)
        }

        deinit {
            if !closed { try? handle.close() }
        }

        /// Same path rules as the reader; isolated surrogates cannot occur in Swift strings.
        private static func entryName(_ name: String) throws -> (name: String, bytes: Data) {
            let normalized = Paths.nfc(name)
            let scalars = Array(normalized.unicodeScalars)
            guard !scalars.isEmpty, !scalars.contains("\\"), !scalars.contains("\0") else { throw ZipEntryError() }
            if scalars.count >= 2, scalars[1] == ":", scalars[0].isASCII, Character(scalars[0]).isLetter {
                throw ZipEntryError()
            }
            for part in scalars.split(separator: "/", omittingEmptySubsequences: false) {
                if part.isEmpty || part.elementsEqual(["."]) || part.elementsEqual([".", "."]) {
                    throw ZipEntryError()
                }
            }
            let bytes = Data(normalized.utf8)
            if bytes.count > 0xFFFF { throw ZipLimitError() }
            return (normalized, bytes)
        }

        func add(name rawName: String, data: Data) throws {
            precondition(!finished)
            let (name, nameBytes) = try Self.entryName(rawName)
            guard !names.contains(name) else { throw ZipEntryError() }
            names.insert(name)
            count += 1
            guard count < Self.zip64Count, data.count < Self.zip64Size else { throw ZipLimitError() }
            let localOffset = offset
            let entryEnd = localOffset + 30 + nameBytes.count + data.count
            guard entryEnd < Self.zip64Size,
                  central.count + 46 + nameBytes.count < Self.zip64Size else { throw ZipLimitError() }
            let crc = CRC32.checksum(data)
            let flags: UInt16 = nameBytes.contains(where: { $0 > 0x7F }) ? 0x0800 : 0

            var header = Data(capacity: 30 + nameBytes.count)
            header.appendLE(UInt32(0x0403_4B50))
            header.appendLE(UInt16(20)) // version needed
            header.appendLE(flags)
            header.appendLE(UInt16(0)) // STORE
            header.appendLE(UInt16(0)) // time
            header.appendLE(Self.dosDate)
            header.appendLE(crc)
            header.appendLE(UInt32(data.count))
            header.appendLE(UInt32(data.count))
            header.appendLE(UInt16(nameBytes.count))
            header.appendLE(UInt16(0)) // extra length
            header.append(nameBytes)
            try handle.write(contentsOf: header)
            if !data.isEmpty {
                try handle.write(contentsOf: data)
            }
            offset = entryEnd

            central.appendLE(UInt32(0x0201_4B50))
            central.appendLE(UInt16(20)) // version made by (MS-DOS host)
            central.appendLE(UInt16(20)) // version needed
            central.appendLE(flags)
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(Self.dosDate)
            central.appendLE(crc)
            central.appendLE(UInt32(data.count))
            central.appendLE(UInt32(data.count))
            central.appendLE(UInt16(nameBytes.count))
            central.appendLE(UInt16(0)) // extra
            central.appendLE(UInt16(0)) // comment
            central.appendLE(UInt16(0)) // disk number start
            central.appendLE(UInt16(0)) // internal attributes
            central.appendLE(UInt32(0)) // external attributes
            central.appendLE(UInt32(localOffset))
            central.append(nameBytes)
        }

        /// Writes the central directory and end-of-central-directory record, then closes the file.
        func finish() throws {
            precondition(!finished)
            finished = true
            guard offset + central.count < Self.zip64Size else { throw ZipLimitError() }
            var end = Data(capacity: 22)
            end.appendLE(UInt32(0x0605_4B50))
            end.appendLE(UInt16(0))
            end.appendLE(UInt16(0))
            end.appendLE(UInt16(count))
            end.appendLE(UInt16(count))
            end.appendLE(UInt32(central.count))
            end.appendLE(UInt32(offset))
            end.appendLE(UInt16(0))
            try handle.write(contentsOf: central)
            try handle.write(contentsOf: end)
            try handle.synchronize()
            closed = true
            try handle.close()
        }
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    mutating func appendLE(_ value: UInt32) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
