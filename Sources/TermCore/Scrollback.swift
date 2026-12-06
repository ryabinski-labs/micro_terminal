import Compression
import Foundation

public struct SearchMatch: Equatable, Sendable {
    public var line: Int
    public var column: Int
    public init(line: Int, column: Int) { self.line = line; self.column = column }
}

public struct SearchResult: Sendable {
    public var matches: [SearchMatch] = []
    /// Largest number of decompressed bytes held at once during the search.
    public var peakScratchBytes = 0
    public init() {}
}

/// Compressed RAM history (DL-006, REQ-009).
///
/// Rows stay in the in-memory ring while output is active; `trim()` packs the
/// retained rows into sealed 64 KB blocks compressed with LZ4 through the
/// Compression framework. That keeps a burst from compressing rows that the cap
/// would immediately evict, and gives the idle window the same compressed history.
/// Once `capacityLines` is reached the oldest lines are evicted in whole-block
/// units (S6: "discarded in 64 KB block units and footprint does not grow"),
/// and every block is mmap'd and munmap'd through BlockAllocator so macOS gets
/// the physical pages back.
public final class Scrollback {
    public static let blockBytes = 65_536

    public let capacityLines: Int

    /// A sealed, compressed block of history.
    private struct SealedBlock {
        let pointer: UnsafeMutableRawPointer  // BlockAllocator block; first `bytes` used
        let bytes: Int                        // stored size (compressed, or raw if incompressible)
        let rawLen: Int                       // decompressed size
        let lineCount: Int
        let compressed: Bool
    }

    private var blocks: [SealedBlock] = []
    private var sealedLineCount = 0

    /// Newest rows in arrival order. `hotStart` is the first live row; advancing it
    /// drops old rows without shifting the whole array on every `cat` line.
    private var hot: [Line] = []
    private var hotStart = 0

    private var rawBlock: UnsafeMutableRawPointer? = nil
    private var rawUsed = 0
    /// Reusable LZ4 destination scratch for sealing (avoids a fresh 64 KB alloc +
    /// zero-fill per sealed block — a 100 MB cat seals ~1600 blocks, SC-018-a).
    private var compressScratch: [UInt8]? = nil
    /// Lines currently held by the open (not yet sealed) raw write block. They count
    /// toward `count` and are readable/searchable even before the block is sealed.
    private var rawLineCount = 0
    private var rawCacheValid = false
    private var rawCacheLines: [Line] = []

    /// Interned styles: styleID -> Style. ID 0 is the default style.
    private var styleTable: [Style] = [Style()]
    private var styleIDs: [Style: UInt32] = [Style(): 0]

    /// Decoded lines of the most recently read sealed block (sequential-read cache).
    private var decodedCachePointer: UnsafeMutableRawPointer?
    private var decodedCacheLines: [Line] = []

    public init(capacityLines: Int) {
        self.capacityLines = capacityLines
    }

    deinit {
        for block in blocks { BlockAllocator.release(block.pointer, bytes: block.bytes) }
        if let raw = rawBlock { BlockAllocator.release(raw) }
    }

    public var count: Int { sealedLineCount + rawLineCount + liveHotCount }

    /// Bytes held for history: uncompressed hot rows plus compressed blocks.
    /// The open write block is working set rather than history and is not counted.
    public var storageBytes: Int {
        var bytes = hotBytes
        for block in blocks { bytes += block.bytes }
        return bytes
    }

    /// Bytes held by uncompressed hot rows only.
    public var hotBytes: Int {
        var bytes = 0
        for index in hotStart..<hot.count { bytes += encodedSize(of: hot[index]) }
        return bytes
    }

    private var liveHotCount: Int { hot.count - hotStart }

    private func compactHot() {
        guard hotStart > 0 else { return }
        hot.removeFirst(hotStart)
        hotStart = 0
    }

    // MARK: - Appending

    /// Dead rows at the front of `hot` are reclaimed in batches. Advancing `hotStart`
    /// is O(1) per line; `compactHot()` shifts the array only once per hotBatch rows,
    /// so a 100 MB cat does not memmove the ring on every line (SC-018-a).
    private static let hotBatch = 1_024

    public func append(_ line: Line) {
        guard capacityLines > 0 else { return }
        hot.append(line)
        let live = liveHotCount
        if live > capacityLines {
            hotStart += live - capacityLines
            if hotStart >= Self.hotBatch {
                compactHot()
            }
        }
        evictIfNeeded()
    }

    /// Encode the oldest `count` hot lines into the raw write block, then drop them.
    private func evictHotLines(count: Int) {
        compactHot()
        guard count > 0, count <= hot.count else { return }
        for index in 0..<count {
            appendLine(hot[index])
        }
        hot.removeFirst(count)
    }

    /// Encode `line` directly into the open raw block — no intermediate buffer.
    private func appendLine(_ line: Line) {
        let size = encodedSize(of: line)
        guard size <= Self.blockBytes else { return } // a line larger than a block cannot be stored
        if rawBlock == nil { rawBlock = BlockAllocator.allocate() }
        if rawUsed + size > Self.blockBytes {
            sealRawBlock()
        }
        guard let raw = rawBlock else { return }
        writeEncoded(line, into: raw.advanced(by: rawUsed))
        rawUsed += size
        rawLineCount += 1
        rawCacheValid = false
    }

    private func evictIfNeeded() {
        while count > capacityLines {
            if !blocks.isEmpty {
                let block = blocks.removeFirst()
                sealedLineCount -= block.lineCount
                if decodedCachePointer == block.pointer {
                    decodedCachePointer = nil
                    decodedCacheLines = []
                }
                BlockAllocator.release(block.pointer, bytes: block.bytes)
            } else if rawLineCount > 0 {
                if let raw = rawBlock { BlockAllocator.release(raw) }
                rawBlock = nil
                rawUsed = 0
                rawLineCount = 0
                rawCacheValid = false
                rawCacheLines = []
            } else {
                break
            }
        }
    }

    // MARK: - Reading

    public func line(_ index: Int) -> Line {
        guard index >= 0, index < count else { return Line() }
        if index >= sealedLineCount + rawLineCount {
            return hot[hotStart + index - sealedLineCount - rawLineCount]
        }
        if index >= sealedLineCount {
            return rawLinesCached()[index - sealedLineCount]
        }
        var remaining = index
        for block in blocks {
            if remaining < block.lineCount {
                return decodedLines(of: block)[remaining]
            }
            remaining -= block.lineCount
        }
        return Line()
    }

    /// Lines of the open raw write block, parsed on demand and cached until the
    /// block changes (sequential readers pay for one parse).
    private func rawLinesCached() -> [Line] {
        if rawCacheValid { return rawCacheLines }
        guard let raw = rawBlock, rawUsed > 0 else {
            rawCacheLines = []
            return rawCacheLines
        }
        let bytes = raw.withMemoryRebound(to: UInt8.self, capacity: rawUsed) {
            Array(UnsafeBufferPointer(start: $0, count: rawUsed))
        }
        var lines: [Line] = []
        lines.reserveCapacity(rawLineCount)
        var pos = 0
        while pos < bytes.count {
            let (line, next) = decodeLine(bytes, from: pos)
            lines.append(line)
            pos = next
        }
        rawCacheLines = lines
        rawCacheValid = true
        return lines
    }

    private func decodedLines(of block: SealedBlock) -> [Line] {
        if decodedCachePointer == block.pointer, !decodedCacheLines.isEmpty {
            return decodedCacheLines
        }
        let bytes = decompress(block)
        var lines: [Line] = []
        lines.reserveCapacity(block.lineCount)
        var pos = 0
        while pos < bytes.count {
            let (line, next) = decodeLine(bytes, from: pos)
            lines.append(line)
            pos = next
        }
        decodedCachePointer = block.pointer
        decodedCacheLines = lines
        return lines
    }

    // MARK: - Trimming and pressure release

    /// Compress every hot row into sealed blocks and release unused blocks.
    /// Content is preserved: every line reads back identical (SC-006-d).
    public func trim() {
        compactHot()
        if !hot.isEmpty {
            evictHotLines(count: hot.count)
            // Encoding leaves the array's capacity allocated; release it so a
            // trimmed window holds no row storage at all (SC-006-d).
            hot = []
        }
        // A hidden window should hold no parsed history: drop the decode caches so
        // their Line/String/Style buffers return to the allocator (SC-006-e hidden
        // budget). They re-populate lazily on the next read.
        decodedCachePointer = nil
        decodedCacheLines = []
        rawCacheValid = false
        rawCacheLines = []
    }

    /// Drop history older than the newest `keepingNewest` lines; returns lines dropped.
    /// Used on critical memory pressure (DL-007): the caller inserts the marker line.
    @discardableResult
    public func releaseHistory(keepingNewest: Int) -> Int {
        let total = count
        guard total > keepingNewest else { return 0 }
        let dropped = total - keepingNewest
        var all: [Line] = []
        all.reserveCapacity(total)
        for block in blocks { all.append(contentsOf: decodedLines(of: block)) }
        all.append(contentsOf: rawLinesCached())
        compactHot()
        all.append(contentsOf: hot)
        for block in blocks { BlockAllocator.release(block.pointer, bytes: block.bytes) }
        blocks = []
        sealedLineCount = 0
        hot = []
        hotStart = 0
        decodedCachePointer = nil
        decodedCacheLines = []
        if let raw = rawBlock { BlockAllocator.release(raw); rawBlock = nil; rawUsed = 0 }
        rawLineCount = 0
        rawCacheValid = false
        rawCacheLines = []
        hot = Array(all.suffix(keepingNewest))
        hotStart = 0
        return dropped
    }

    /// Insert a line at the very top of history (used for the critical-pressure marker,
    /// SC-008-a). The marker must survive at index 0, so this does not evict; the hot
    /// ring may transiently exceed the capacity by one until the next append trims it.
    public func prepend(_ line: Line) {
        compactHot()
        hot.insert(line, at: 0)
    }

    /// The marker line inserted at the top of history after a critical-pressure release.
    public static func markerLine(dropped: Int) -> Line {
        Line(text: "— \(dropped) lines of history released to free memory —")
    }

    // MARK: - Search

    /// Search all history oldest-first. Decompresses one block at a time and scans
    /// the raw bytes, so peak scratch stays bounded (SC-013-b, ≤ 2 MB). The open raw
    /// write block is scanned directly (it is already uncompressed encoded bytes).
    public func search(_ needle: String) -> SearchResult {
        var result = SearchResult()
        guard !needle.isEmpty else { return result }
        let needleBytes = Array(needle.utf8)
        var lineNumber = 0
        var peak = 0
        for block in blocks {
            let bytes = decompress(block)
            peak = max(peak, bytes.count)
            lineNumber = scanEncoded(bytes, startLine: lineNumber, needleBytes: needleBytes,
                                     into: &result.matches)
        }
        if let raw = rawBlock, rawUsed > 0 {
            let bytes = raw.withMemoryRebound(to: UInt8.self, capacity: rawUsed) {
                Array(UnsafeBufferPointer(start: $0, count: rawUsed))
            }
            lineNumber = scanEncoded(bytes, startLine: lineNumber, needleBytes: needleBytes,
                                     into: &result.matches)
        }
        for i in hotStart..<hot.count {
            let line = hot[i]
            var searchFrom = line.text.startIndex
            while let range = line.text.range(of: needle, range: searchFrom..<line.text.endIndex) {
                let column = line.text.distance(from: line.text.startIndex, to: range.lowerBound)
                result.matches.append(SearchMatch(line: lineNumber + i - hotStart, column: column))
                searchFrom = range.upperBound
            }
        }
        result.peakScratchBytes = peak
        return result
    }

    /// Walk encoded lines in `bytes`, matching `needleBytes` inside each line's text.
    /// Returns the next global line number after the last line scanned.
    private func scanEncoded(_ bytes: [UInt8], startLine: Int, needleBytes: [UInt8],
                             into matches: inout [SearchMatch]) -> Int {
        var lineNumber = startLine
        var pos = 0
        while pos < bytes.count {
            var p = pos
            let textLen = readLEB(bytes, &p)
            let textStart = p
            p += textLen
            var scanFrom = textStart
            while let range = indexOf(bytes, needleBytes, from: scanFrom, limit: textStart + textLen) {
                matches.append(SearchMatch(line: lineNumber, column: range.lowerBound - textStart))
                scanFrom = range.upperBound
            }
            p += 1 // wrapped flag
            let runCount = readLEB(bytes, &p)
            for _ in 0..<runCount {
                _ = readLEB(bytes, &p)
                _ = readLEB(bytes, &p)
            }
            pos = p
            lineNumber += 1
        }
        return lineNumber
    }

    // MARK: - Encoding

    /// Write one encoded line straight into `dst` (a raw-block slot sized by
    /// `encodedSize(of:)`). Avoids a per-line heap buffer on the scroll path.
    private func writeEncoded(_ line: Line, into dst: UnsafeMutableRawPointer) {
        let bytes = dst.assumingMemoryBound(to: UInt8.self)
        var pos = 0
        let text = line.text.utf8
        let textLen = text.count
        pos += writeLEB(textLen, at: bytes, pos: pos)
        for byte in text {
            bytes[pos] = byte
            pos += 1
        }
        bytes[pos] = line.wrapped ? 1 : 0
        pos += 1
        let runs = styleRuns(of: line.styles)
        pos += writeLEB(runs.count, at: bytes, pos: pos)
        for run in runs {
            pos += writeLEB(run.length, at: bytes, pos: pos)
            pos += writeLEB(Int(run.styleID), at: bytes, pos: pos)
        }
    }

    /// Write `value` as LEB128 at `pos`; returns the number of bytes written.
    @discardableResult
    private func writeLEB(_ value: Int, at bytes: UnsafeMutablePointer<UInt8>, pos: Int) -> Int {
        var v = value
        var p = pos
        repeat {
            var byte = UInt8(v & 0x7F)
            v >>= 7
            if v > 0 { byte |= 0x80 }
            bytes[p] = byte
            p += 1
        } while v > 0
        return p - pos
    }

    private func sealRawBlock() {
        guard rawUsed > 0, let raw = rawBlock else { return }
        if compressScratch == nil { compressScratch = [UInt8](repeating: 0, count: Self.blockBytes) }
        let compLen = raw.withMemoryRebound(to: UInt8.self, capacity: rawUsed) { src in
            compressScratch!.withUnsafeMutableBufferPointer { dst in
                compression_encode_buffer(dst.baseAddress!, dst.count, src, rawUsed, nil, COMPRESSION_LZ4)
            }
        }
        // rawLineCount already tracks the lines encoded into this block (appendLine
        // increments it); re-parsing the payload to count would be a wasted pass.
        let lineCount = rawLineCount
        if compLen > 0 && compLen < rawUsed {
            let block = BlockAllocator.allocate(compLen)
            _ = block.withMemoryRebound(to: UInt8.self, capacity: compLen) { dst in
                memcpy(dst, compressScratch!, compLen)
            }
            blocks.append(SealedBlock(pointer: block, bytes: compLen, rawLen: rawUsed, lineCount: lineCount, compressed: true))
        } else {
            // Incompressible payload: store the raw bytes so nothing is ever lost.
            let block = BlockAllocator.allocate(rawUsed)
            _ = block.withMemoryRebound(to: UInt8.self, capacity: rawUsed) { dst in
                raw.withMemoryRebound(to: UInt8.self, capacity: rawUsed) { src in
                    memcpy(dst, src, rawUsed)
                }
            }
            blocks.append(SealedBlock(pointer: block, bytes: rawUsed, rawLen: rawUsed, lineCount: lineCount, compressed: false))
        }
        sealedLineCount += lineCount
        rawUsed = 0
        rawLineCount = 0
        rawCacheValid = false
        rawCacheLines = []
    }

    private func readLEBPtr(_ bytes: UnsafePointer<UInt8>, _ count: Int, _ pos: inout Int) -> Int {
        var result = 0, shift = 0
        while pos < count {
            let byte = bytes[pos]; pos += 1
            result |= Int(byte & 0x7F) << shift
            if byte & 0x80 == 0 { break }
            shift += 7
        }
        return result
    }

    private func decompress(_ block: SealedBlock) -> [UInt8] {
        if !block.compressed {
            return block.pointer.withMemoryRebound(to: UInt8.self, capacity: block.bytes) {
                Array(UnsafeBufferPointer(start: $0, count: block.bytes))
            }
        }
        var out = [UInt8](repeating: 0, count: block.rawLen)
        let n = out.withUnsafeMutableBufferPointer { dst in
            block.pointer.withMemoryRebound(to: UInt8.self, capacity: block.bytes) { src in
                compression_decode_buffer(dst.baseAddress!, dst.count, src, block.bytes, nil, COMPRESSION_LZ4)
            }
        }
        precondition(n == block.rawLen, "Scrollback: LZ4 decompression mismatch")
        return out
    }

    private func encodedSize(of line: Line) -> Int {
        let textBytes = line.text.utf8.count
        let runs = styleRuns(of: line.styles)
        var size = lebSize(textBytes) + textBytes + 1 + lebSize(runs.count)
        for run in runs { size += lebSize(run.length) + lebSize(Int(run.styleID)) }
        return size
    }

    private func styleRuns(of styles: [Style]) -> [(styleID: UInt32, length: Int)] {
        guard let first = styles.first else { return [] }
        // Cat/vanilla output has one style per row; hashing every column (~111 per
        // line, ~1.8M lines for a 100 MB cat) dominated the feed path (SC-018-a).
        var uniform = true
        for style in styles where style != first {
            uniform = false
            break
        }
        if uniform { return [(styleID(for: first), styles.count)] }

        var runs: [(styleID: UInt32, length: Int)] = []
        for style in styles {
            let id = styleID(for: style)
            if let last = runs.last, last.styleID == id {
                runs[runs.count - 1].length += 1
            } else {
                runs.append((id, 1))
            }
        }
        return runs
    }

    private func styleID(for style: Style) -> UInt32 {
        if let id = styleIDs[style] { return id }
        let id = UInt32(styleTable.count)
        styleTable.append(style)
        styleIDs[style] = id
        return id
    }

    private func style(_ id: UInt32) -> Style {
        Int(id) < styleTable.count ? styleTable[Int(id)] : Style()
    }

    private func lebSize(_ value: Int) -> Int {
        var v = value, size = 1
        v >>= 7
        while v > 0 { size += 1; v >>= 7 }
        return size
    }

    private func readLEB(_ bytes: [UInt8], _ pos: inout Int) -> Int {
        var result = 0, shift = 0
        while pos < bytes.count {
            let byte = bytes[pos]; pos += 1
            result |= Int(byte & 0x7F) << shift
            if byte & 0x80 == 0 { break }
            shift += 7
        }
        return result
    }

    private func decodeLine(_ bytes: [UInt8], from pos0: Int) -> (line: Line, next: Int) {
        var pos = pos0
        let textLen = readLEB(bytes, &pos)
        let text = String(decoding: bytes[pos..<pos + textLen], as: UTF8.self)
        pos += textLen
        let wrapped = bytes[pos] == 1
        pos += 1
        let runCount = readLEB(bytes, &pos)
        var runs: [(styleID: UInt32, length: Int)] = []
        runs.reserveCapacity(runCount)
        var styleCount = 0
        for _ in 0..<runCount {
            let length = readLEB(bytes, &pos)
            let id = UInt32(readLEB(bytes, &pos))
            runs.append((id, length))
            styleCount += length
        }
        var styles: [Style] = []
        styles.reserveCapacity(styleCount)
        for run in runs {
            let style = self.style(run.styleID)
            for _ in 0..<run.length { styles.append(style) }
        }
        return (Line(text: text, styles: styles, wrapped: wrapped), pos)
    }

    private func indexOf(_ bytes: [UInt8], _ needle: [UInt8], from: Int, limit: Int) -> Range<Int>? {
        guard needle.count <= limit - from else { return nil }
        if needle.count == 1 {
            var i = from
            while i < limit {
                if bytes[i] == needle[0] { return i..<i + 1 }
                i += 1
            }
            return nil
        }
        var i = from
        let last = limit - needle.count
        while i <= last {
            if bytes[i] == needle[0] {
                var j = 1
                while j < needle.count && bytes[i + j] == needle[j] { j += 1 }
                if j == needle.count { return i..<i + needle.count }
            }
            i += 1
        }
        return nil
    }
}
