import Compression
import Foundation

extension HistoryArchive {
    /// ZIP structure is corrupt or uses an unsupported feature (mapped to `backupIncomplete`).
    struct ZipArchiveError: Error {}

    /// Single-volume ZIP32 reader (port of chat-demo `zipReader.ts`): STORE / DEFLATE, CRC-32 and size
    /// verification, UTF-8 names (flag bit 11, otherwise ASCII only), NFC names, path safety.
    /// ZIP64, encryption, multi-volume archives and symlinks are rejected.
    ///
    /// The archive is memory-mapped; entries are yielded in physical order and each yielded entry
    /// must be read or skipped (both verify size and CRC) before requesting the next one.
    final class ZipReader {
        struct Item {
            let path: String
            let size: Int
            fileprivate let index: Int
            fileprivate let start: Int
        }

        private struct Entry {
            var path: String
            var name: [UInt8]
            var flags: Int
            var method: Int
            var crc: UInt32
            var compressedSize: Int
            var size: Int
            var offset: Int
        }

        private let data: Data
        private var entries: [Entry] = []
        private var directoryOffset = 0
        private var position = 0
        private var pending: Int?

        /// Local file header signature `PK\x03\x04`, used to tell ZIPs from other files before parsing.
        static func isZip(_ data: Data) -> Bool {
            data.count >= 4 && data.prefix(4).elementsEqual([0x50, 0x4B, 0x03, 0x04])
        }

        init(data: Data) throws {
            self.data = data
            try readDirectory()
        }

        // MARK: - Iteration

        /// Next file entry (directory entries are validated and skipped); nil at the end.
        func next() throws -> Item? {
            if pending != nil { throw ZipArchiveError() }
            while position < entries.count {
                let index = position
                position += 1
                let entry = entries[index]
                let boundary = index + 1 < entries.count ? entries[index + 1].offset : directoryOffset
                let start = try readEntryOffset(entry, boundary: boundary)
                if entry.path.hasSuffix("/") { continue }
                pending = index
                return Item(path: entry.path, size: entry.size, index: index, start: start)
            }
            return nil
        }

        /// Reads the whole entry (sizes are known up front: one allocation, no quadratic copies).
        func read(_ item: Item) throws -> Data {
            var output = Data()
            output.reserveCapacity(item.size)
            try process(item) { chunk in
                if let base = chunk.baseAddress {
                    output.append(base.assumingMemoryBound(to: UInt8.self), count: chunk.count)
                }
            }
            return output
        }

        /// Unneeded entries are still decoded to verify size and CRC.
        func skip(_ item: Item) throws {
            try process(item) { _ in }
        }

        private func process(_ item: Item, sink: (UnsafeRawBufferPointer) -> Void) throws {
            guard pending == item.index else { throw ZipArchiveError() }
            let entry = entries[item.index]
            var written = 0
            var crc = CRC32()
            func emit(_ chunk: UnsafeRawBufferPointer) throws {
                written += chunk.count
                if written > entry.size { throw ZipArchiveError() }
                crc.update(chunk)
                sink(chunk)
            }
            try data.withUnsafeBytes { raw in
                let source = UnsafeRawBufferPointer(rebasing: raw[item.start ..< item.start + entry.compressedSize])
                if entry.method == 0 {
                    try emit(source)
                } else {
                    try Self.inflate(source, emit: emit)
                }
            }
            guard written == entry.size, crc.value == entry.crc else { throw ZipArchiveError() }
            pending = nil
        }

        /// Raw DEFLATE (RFC 1951) via Apple's Compression framework (`COMPRESSION_ZLIB` has no zlib header).
        private static func inflate(_ source: UnsafeRawBufferPointer,
                                    emit: (UnsafeRawBufferPointer) throws -> Void) throws {
            guard let base = source.baseAddress, source.count > 0 else { return }
            let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
            defer { stream.deallocate() }
            guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
                == COMPRESSION_STATUS_OK else { throw ZipArchiveError() }
            defer { compression_stream_destroy(stream) }
            let capacity = 256 * 1024
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
            defer { buffer.deallocate() }
            stream.pointee.src_ptr = base.assumingMemoryBound(to: UInt8.self)
            stream.pointee.src_size = source.count
            let flags = Int32(COMPRESSION_STREAM_FINALIZE.rawValue)
            while true {
                stream.pointee.dst_ptr = buffer
                stream.pointee.dst_size = capacity
                let inputBefore = stream.pointee.src_size
                let status = compression_stream_process(stream, flags)
                let produced = capacity - stream.pointee.dst_size
                if produced > 0 {
                    try emit(UnsafeRawBufferPointer(start: buffer, count: produced))
                }
                switch status {
                case COMPRESSION_STATUS_END:
                    return
                case COMPRESSION_STATUS_OK:
                    // Truncated stream: no progress possible.
                    if produced == 0, stream.pointee.src_size == inputBefore { throw ZipArchiveError() }
                default:
                    throw ZipArchiveError()
                }
            }
        }

        // MARK: - Structure

        private func u16(_ offset: Int) -> Int {
            data.withUnsafeBytes { Int(UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self))) }
        }

        private func u32(_ offset: Int) -> Int {
            data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))) }
        }

        private func bytes(_ start: Int, _ length: Int) throws -> [UInt8] {
            guard start >= 0, length >= 0, start + length <= data.count else { throw ZipArchiveError() }
            return data.withUnsafeBytes { Array($0[start ..< start + length]) }
        }

        private func check(_ start: Int, _ length: Int) throws {
            guard start >= 0, length >= 0, start + length <= data.count else { throw ZipArchiveError() }
        }

        /// ZIP64, multi-volume and encryption extras are not part of the export format.
        private static func checkExtra(_ bytes: ArraySlice<UInt8>) throws {
            let extra = Array(bytes)
            var offset = 0
            while offset < extra.count {
                guard offset + 4 <= extra.count else { throw ZipArchiveError() }
                let id = Int(extra[offset]) | Int(extra[offset + 1]) << 8
                if id == 1 { throw ZipArchiveError() }
                offset += 4 + (Int(extra[offset + 2]) | Int(extra[offset + 3]) << 8)
                guard offset <= extra.count else { throw ZipArchiveError() }
            }
        }

        private static func decodePath(_ bytes: [UInt8], flags: Int) throws -> String {
            // Non-UTF-8 names are only accepted when ASCII, so attachment paths decode exactly.
            if flags & 0x800 == 0, bytes.contains(where: { $0 > 0x7F }) { throw ZipArchiveError() }
            var scalars = String.UnicodeScalarView()
            var iterator = bytes.makeIterator()
            var decoder = UTF8()
            decoding: while true {
                switch decoder.decode(&iterator) {
                case let .scalarValue(scalar): scalars.append(scalar)
                case .emptyInput: break decoding
                case .error: throw ZipArchiveError()
                }
            }
            if scalars.first == "\u{FEFF}" { scalars.removeFirst() }
            let path = Paths.nfc(String(scalars))
            let pathScalars = Array(path.unicodeScalars)
            guard !pathScalars.isEmpty, !pathScalars.contains("\\"), !pathScalars.contains("\0") else {
                throw ZipArchiveError()
            }
            if pathScalars.count >= 2, pathScalars[1] == ":", pathScalars[0].isASCII,
               Character(pathScalars[0]).isLetter { throw ZipArchiveError() }
            let body = pathScalars.last == "/" ? pathScalars.dropLast() : pathScalars[...]
            let parts = body.split(separator: "/", omittingEmptySubsequences: false)
            for part in parts {
                if part.isEmpty || part.elementsEqual(["."]) || part.elementsEqual([".", "."]) {
                    throw ZipArchiveError()
                }
            }
            return path
        }

        private func readDirectory() throws {
            let size = data.count
            guard size >= 22 else { throw ZipArchiveError() }
            let tailStart = max(0, size - 22 - 0xFFFF)
            var end = size - 22
            while end >= tailStart, u32(end) != 0x0605_4B50 || end + 22 + u16(end + 20) != size {
                end -= 1
            }
            guard end >= tailStart else { throw ZipArchiveError() }
            let count = u16(end + 10)
            let directorySize = u32(end + 12)
            let offset = u32(end + 16)
            guard u16(end + 4) == 0, u16(end + 6) == 0, u16(end + 8) == count, count != 0xFFFF,
                  directorySize != 0xFFFF_FFFF, offset != 0xFFFF_FFFF, offset + directorySize == end else {
                throw ZipArchiveError()
            }
            var entries: [Entry] = []
            entries.reserveCapacity(count)
            var identities = Set<String>()
            var cursor = 0
            for _ in 0 ..< count {
                guard cursor + 46 <= directorySize else { throw ZipArchiveError() }
                let base = offset + cursor
                guard u32(base) == 0x0201_4B50 else { throw ZipArchiveError() }
                let flags = u16(base + 8)
                let method = u16(base + 10)
                let compressedSize = u32(base + 20)
                let entrySize = u32(base + 24)
                let nameLength = u16(base + 28)
                let extraLength = u16(base + 30)
                let next = cursor + 46 + nameLength + extraLength + u16(base + 32)
                let entryOffset = u32(base + 42)
                // Only deflate options, data descriptor and UTF-8 flags are allowed.
                guard flags & ~0x80E == 0, method == 0 || method == 8,
                      compressedSize != 0xFFFF_FFFF, entrySize != 0xFFFF_FFFF,
                      method != 0 || compressedSize == entrySize,
                      entryOffset < offset, u16(base + 34) == 0,
                      (u32(base + 38) >> 16) & 0xF000 != 0xA000,
                      next <= directorySize else { throw ZipArchiveError() }
                let name = try bytes(base + 46, nameLength)
                let path = try Self.decodePath(name, flags: flags)
                // Directories and files with the same name cannot overwrite each other either.
                let isDirectory = path.hasSuffix("/")
                let identity = isDirectory ? String(path.dropLast()) : path
                guard !identities.contains(identity), !isDirectory || entrySize == 0 else { throw ZipArchiveError() }
                identities.insert(identity)
                try Self.checkExtra(try bytes(base + 46 + nameLength, extraLength)[...])
                entries.append(Entry(path: path, name: name, flags: flags, method: method, crc: UInt32(u32(base + 16)),
                                     compressedSize: compressedSize, size: entrySize, offset: entryOffset))
                cursor = next
            }
            guard cursor == directorySize else { throw ZipArchiveError() }
            self.entries = entries.enumerated()
                .sorted { $0.element.offset != $1.element.offset ? $0.element.offset < $1.element.offset : $0.offset < $1.offset }
                .map(\.element)
            directoryOffset = offset
        }

        private func readEntryOffset(_ entry: Entry, boundary: Int) throws -> Int {
            guard entry.offset + 30 <= boundary else { throw ZipArchiveError() }
            try check(entry.offset, 30)
            let nameLength = u16(entry.offset + 26)
            let extraLength = u16(entry.offset + 28)
            let start = entry.offset + 30 + nameLength + extraLength
            let end = start + entry.compressedSize
            guard u32(entry.offset) == 0x0403_4B50, u16(entry.offset + 6) == entry.flags,
                  u16(entry.offset + 8) == entry.method, nameLength == entry.name.count, end <= boundary else {
                throw ZipArchiveError()
            }
            for (position, expected) in [(14, Int(entry.crc)), (18, entry.compressedSize), (22, entry.size)] {
                let actual = u32(entry.offset + position)
                if actual != expected, entry.flags & 8 == 0 || actual != 0 { throw ZipArchiveError() }
            }
            let metadata = try bytes(entry.offset + 30, nameLength + extraLength)
            guard metadata.prefix(nameLength).elementsEqual(entry.name) else { throw ZipArchiveError() }
            try Self.checkExtra(metadata[nameLength...])
            if entry.flags & 8 != 0 {
                guard end + 12 <= boundary else { throw ZipArchiveError() }
                let available = min(16, boundary - end)
                try check(end, available)
                let shift = available >= 4 && u32(end) == 0x0807_4B50 ? 4 : 0
                guard shift + 12 <= available, u32(end + shift) == Int(entry.crc),
                      u32(end + shift + 4) == entry.compressedSize, u32(end + shift + 8) == entry.size else {
                    throw ZipArchiveError()
                }
            }
            return start
        }
    }
}
