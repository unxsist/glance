import Foundation

/// A small zlib (RFC 1950/1951) compressor, so the flasher can use the ROM's
/// compressed-download commands without linking zlib.
///
/// LZ77 with hash chains over a 32 KiB window, then one dynamic-Huffman block
/// per 32 Ki symbols. Not as tight as zlib -9, but within a few percent on
/// firmware images, which is what matters for a 90 KB/s link.
public enum Deflate {
    /// The result of `zlib(_:)`.
    public struct Output: Sendable {
        /// The zlib stream: 2-byte header, deflate blocks, Adler-32.
        public var data: Data
        /// (compressed byte offset, uncompressed bytes fully described by the
        /// stream up to that offset), increasing. Lets the flasher work out
        /// how much flash each compressed packet will write, as esptool does
        /// by running a decompressor alongside.
        var checkpoints: [(compressed: Int, uncompressed: Int)]

        /// How many uncompressed bytes a decoder can produce from the first
        /// `compressedBytes` bytes of the stream.
        public func uncompressedCount(afterCompressedBytes compressedBytes: Int) -> Int {
            var lo = 0, hi = checkpoints.count - 1, best = 0
            while lo <= hi {
                let mid = (lo + hi) / 2
                if checkpoints[mid].compressed <= compressedBytes {
                    best = checkpoints[mid].uncompressed
                    lo = mid + 1
                } else {
                    hi = mid - 1
                }
            }
            return best
        }
    }

    /// Compresses `input` into a zlib stream.
    public static func zlib(_ input: Data, maxChain: Int = 256) -> Output {
        let bytes = [UInt8](input)
        var writer = BitWriter()
        writer.bytes.reserveCapacity(bytes.count / 2 + 64)
        // CMF: deflate, 32 KiB window. FLG: level "max", FCHECK so (CMF*256+FLG) % 31 == 0.
        writer.bytes.append(0x78)
        writer.bytes.append(0xDA)
        var checkpoints: [(Int, Int)] = [(0, 0)]

        let symbols = lz77(bytes, maxChain: maxChain)
        let blockSize = 32 * 1024
        var start = 0
        var position = 0
        if symbols.isEmpty {
            // An empty final stored block.
            writer.write(1, bits: 1)
            writer.write(0, bits: 2)
            writer.alignToByte()
            writer.bytes += [0x00, 0x00, 0xFF, 0xFF]
        }
        while start < symbols.count {
            let end = min(start + blockSize, symbols.count)
            writeDynamicBlock(symbols[start..<end], final: end == symbols.count, writer: &writer,
                              position: &position, checkpoints: &checkpoints)
            start = end
        }
        writer.alignToByte()
        let adler = adler32(bytes)
        writer.bytes += [UInt8(adler >> 24), UInt8((adler >> 16) & 0xFF), UInt8((adler >> 8) & 0xFF), UInt8(adler & 0xFF)]
        checkpoints.append((writer.bytes.count, bytes.count))
        return Output(data: Data(writer.bytes), checkpoints: checkpoints.map { (compressed: $0.0, uncompressed: $0.1) })
    }

    public static func adler32(_ bytes: [UInt8]) -> UInt32 {
        var a: UInt32 = 1, b: UInt32 = 0
        var index = 0
        while index < bytes.count {
            let end = min(index + 5552, bytes.count)
            while index < end {
                a &+= UInt32(bytes[index])
                b &+= a
                index += 1
            }
            a %= 65521
            b %= 65521
        }
        return b << 16 | a
    }

    // MARK: LZ77

    /// A literal (length 0) or a back-reference.
    struct Symbol {
        var literalOrLength: UInt16   // literal byte, or match length 3...258
        var distance: UInt16          // 0 for a literal
    }

    static func lz77(_ data: [UInt8], maxChain: Int) -> [Symbol] {
        let n = data.count
        var out: [Symbol] = []
        out.reserveCapacity(n / 3)
        guard n > 0 else { return out }
        let windowSize = 32 * 1024
        let hashBits = 15
        var head = [Int32](repeating: -1, count: 1 << hashBits)
        var prev = [Int32](repeating: -1, count: windowSize)

        data.withUnsafeBufferPointer { d in
            @inline(__always) func hash(_ i: Int) -> Int {
                (Int(d[i]) << 10 ^ Int(d[i + 1]) << 5 ^ Int(d[i + 2])) & ((1 << hashBits) - 1)
            }
            @inline(__always) func insert(_ i: Int) {
                guard i + 2 < n else { return }
                let h = hash(i)
                prev[i & (windowSize - 1)] = head[h]
                head[h] = Int32(i)
            }
            @inline(__always) func longestMatch(at i: Int) -> (length: Int, distance: Int) {
                guard i + 2 < n else { return (0, 0) }
                let maxLength = min(258, n - i)
                var best = 2, bestDistance = 0
                var candidate = Int(head[hash(i)])
                var chain = maxChain
                while candidate >= 0, i - candidate <= windowSize - 1, chain > 0 {
                    if d[candidate + best] == d[i + best] && d[candidate] == d[i] {
                        var length = 0
                        while length < maxLength && d[candidate + length] == d[i + length] { length += 1 }
                        if length > best {
                            best = length
                            bestDistance = i - candidate
                            if length == maxLength { break }
                        }
                    }
                    let next = Int(prev[candidate & (windowSize - 1)])
                    if next >= candidate { break }
                    candidate = next
                    chain -= 1
                }
                return best >= 3 ? (best, bestDistance) : (0, 0)
            }

            var i = 0
            while i < n {
                var match = longestMatch(at: i)
                if match.length > 0 && match.length < 32 && i + 1 < n {
                    // One step of lazy matching: prefer a longer match starting
                    // at the next byte.
                    insert(i)
                    let next = longestMatch(at: i + 1)
                    if next.length > match.length {
                        out.append(Symbol(literalOrLength: UInt16(d[i]), distance: 0))
                        i += 1
                        match = next
                    } else {
                        out.append(Symbol(literalOrLength: UInt16(match.length), distance: UInt16(match.distance)))
                        for k in (i + 1)..<(i + match.length) { insert(k) }
                        i += match.length
                        continue
                    }
                }
                if match.length > 0 {
                    out.append(Symbol(literalOrLength: UInt16(match.length), distance: UInt16(match.distance)))
                    for k in i..<(i + match.length) { insert(k) }
                    i += match.length
                } else {
                    out.append(Symbol(literalOrLength: UInt16(d[i]), distance: 0))
                    insert(i)
                    i += 1
                }
            }
        }
        return out
    }

    // MARK: Huffman blocks

    static let lengthBase: [Int] = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    static let lengthExtra: [Int] = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    static let distanceBase: [Int] = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
    static let distanceExtra: [Int] = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
    static let codeLengthOrder: [Int] = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

    static let lengthCodeTable: [UInt8] = {
        var table = [UInt8](repeating: 0, count: 259)
        for length in 3...258 {
            var code = 0
            while code + 1 < lengthBase.count && lengthBase[code + 1] <= length { code += 1 }
            table[length] = UInt8(code)
        }
        return table
    }()

    @inline(__always) static func distanceCode(_ distance: Int) -> Int {
        var code = 0
        while code + 1 < distanceBase.count && distanceBase[code + 1] <= distance { code += 1 }
        return code
    }

    private static func writeDynamicBlock(_ symbols: ArraySlice<Symbol>, final: Bool, writer: inout BitWriter,
                                          position: inout Int, checkpoints: inout [(Int, Int)]) {
        var litFreq = [Int](repeating: 0, count: 286)
        var distFreq = [Int](repeating: 0, count: 30)
        var distCodes = [UInt8](repeating: 0, count: symbols.count)
        var index = 0
        for s in symbols {
            if s.distance == 0 {
                litFreq[Int(s.literalOrLength)] += 1
            } else {
                litFreq[257 + Int(lengthCodeTable[Int(s.literalOrLength)])] += 1
                let dc = distanceCode(Int(s.distance))
                distCodes[index] = UInt8(dc)
                distFreq[dc] += 1
            }
            index += 1
        }
        litFreq[256] = 1
        // At least one distance code must exist, and some decoders dislike a
        // single one, so make sure two are present.
        if distFreq.filter({ $0 > 0 }).count < 2 {
            if distFreq[0] == 0 { distFreq[0] = 1 }
            if distFreq[1] == 0 { distFreq[1] = 1 }
        }

        let litLengths = huffmanLengths(litFreq, limit: 15)
        let distLengths = huffmanLengths(distFreq, limit: 15)
        let litCodes = canonicalCodes(litLengths)
        let distCodesTable = canonicalCodes(distLengths)

        var hlit = 286
        while hlit > 257 && litLengths[hlit - 1] == 0 { hlit -= 1 }
        var hdist = 30
        while hdist > 1 && distLengths[hdist - 1] == 0 { hdist -= 1 }

        // Run-length encode the code lengths (RFC 1951 3.2.7).
        let all = Array(litLengths[0..<hlit]) + Array(distLengths[0..<hdist])
        var clSymbols: [(symbol: Int, extra: Int, extraBits: Int)] = []
        var i = 0
        while i < all.count {
            let value = all[i]
            var run = 1
            while i + run < all.count && all[i + run] == value { run += 1 }
            if value == 0 && run >= 3 {
                var left = run
                while left >= 3 {
                    if left >= 11 {
                        let take = min(left, 138)
                        clSymbols.append((18, take - 11, 7))
                        left -= take
                    } else {
                        clSymbols.append((17, left - 3, 3))
                        left = 0
                    }
                }
                for _ in 0..<left { clSymbols.append((0, 0, 0)) }
            } else if value != 0 && run >= 4 {
                clSymbols.append((value, 0, 0))
                var left = run - 1
                while left >= 3 {
                    let take = min(left, 6)
                    clSymbols.append((16, take - 3, 2))
                    left -= take
                }
                for _ in 0..<left { clSymbols.append((value, 0, 0)) }
            } else {
                for _ in 0..<run { clSymbols.append((value, 0, 0)) }
            }
            i += run
        }
        var clFreq = [Int](repeating: 0, count: 19)
        for s in clSymbols { clFreq[s.symbol] += 1 }
        let clLengths = huffmanLengths(clFreq, limit: 7)
        let clCodes = canonicalCodes(clLengths)
        var hclen = 19
        while hclen > 4 && clLengths[codeLengthOrder[hclen - 1]] == 0 { hclen -= 1 }

        writer.write(final ? 1 : 0, bits: 1)
        writer.write(2, bits: 2)
        writer.write(UInt32(hlit - 257), bits: 5)
        writer.write(UInt32(hdist - 1), bits: 5)
        writer.write(UInt32(hclen - 4), bits: 4)
        for k in 0..<hclen { writer.write(UInt32(clLengths[codeLengthOrder[k]]), bits: 3) }
        for s in clSymbols {
            writer.writeCode(clCodes[s.symbol], length: clLengths[s.symbol])
            if s.extraBits > 0 { writer.write(UInt32(s.extra), bits: s.extraBits) }
        }

        index = 0
        for s in symbols {
            if s.distance == 0 {
                let lit = Int(s.literalOrLength)
                writer.writeCode(litCodes[lit], length: litLengths[lit])
                position += 1
            } else {
                let length = Int(s.literalOrLength)
                let lc = Int(lengthCodeTable[length])
                writer.writeCode(litCodes[257 + lc], length: litLengths[257 + lc])
                if lengthExtra[lc] > 0 { writer.write(UInt32(length - lengthBase[lc]), bits: lengthExtra[lc]) }
                let dc = Int(distCodes[index])
                writer.writeCode(distCodesTable[dc], length: distLengths[dc])
                if distanceExtra[dc] > 0 { writer.write(UInt32(Int(s.distance) - distanceBase[dc]), bits: distanceExtra[dc]) }
                position += length
            }
            index += 1
            // Whole bytes written so far are enough to decode up to `position`.
            if index & 63 == 0 { checkpoints.append((writer.bytes.count + (writer.count > 0 ? 1 : 0), position)) }
        }
        writer.writeCode(litCodes[256], length: litLengths[256])
        checkpoints.append((writer.bytes.count + (writer.count > 0 ? 1 : 0), position))
    }

    /// Huffman code lengths no longer than `limit`. Frequencies are flattened
    /// until the tree fits, which costs a fraction of a percent and is far
    /// simpler than package-merge.
    static func huffmanLengths(_ frequencies: [Int], limit: Int) -> [Int] {
        var freq = frequencies
        while true {
            let lengths = unlimitedHuffmanLengths(freq)
            if (lengths.max() ?? 0) <= limit { return lengths }
            freq = freq.map { $0 == 0 ? 0 : max(1, $0 / 2) }
        }
    }

    private static func unlimitedHuffmanLengths(_ freq: [Int]) -> [Int] {
        var lengths = [Int](repeating: 0, count: freq.count)
        let used = freq.indices.filter { freq[$0] > 0 }
        if used.isEmpty { return lengths }
        if used.count == 1 {
            lengths[used[0]] = 1
            return lengths
        }
        // Nodes: leaves first, then internal nodes; parent links give depths.
        var weight = used.map { freq[$0] }
        var parent = [Int](repeating: -1, count: used.count * 2)
        var heap = Array(0..<used.count)   // min-heap of node indices by weight
        func less(_ a: Int, _ b: Int) -> Bool { weight[a] != weight[b] ? weight[a] < weight[b] : a < b }
        func siftDown(_ start: Int) {
            var i = start
            while true {
                let l = 2 * i + 1, r = l + 1
                var m = i
                if l < heap.count && less(heap[l], heap[m]) { m = l }
                if r < heap.count && less(heap[r], heap[m]) { m = r }
                if m == i { return }
                heap.swapAt(i, m)
                i = m
            }
        }
        func siftUp(_ start: Int) {
            var i = start
            while i > 0 {
                let p = (i - 1) / 2
                if !less(heap[i], heap[p]) { return }
                heap.swapAt(i, p)
                i = p
            }
        }
        func pop() -> Int {
            let top = heap[0]
            heap[0] = heap[heap.count - 1]
            heap.removeLast()
            if !heap.isEmpty { siftDown(0) }
            return top
        }
        for i in stride(from: heap.count / 2 - 1, through: 0, by: -1) { siftDown(i) }
        while heap.count > 1 {
            let a = pop(), b = pop()
            let node = weight.count
            weight.append(weight[a] + weight[b])
            parent[a] = node
            parent[b] = node
            heap.append(node)
            siftUp(heap.count - 1)
        }
        for (leaf, symbol) in used.enumerated() {
            var depth = 0
            var node = leaf
            while parent[node] >= 0 {
                depth += 1
                node = parent[node]
            }
            lengths[symbol] = depth
        }
        return lengths
    }

    /// Canonical codes (RFC 1951 3.2.2), bit-reversed for LSB-first output.
    static func canonicalCodes(_ lengths: [Int]) -> [UInt32] {
        let maxLength = lengths.max() ?? 0
        var count = [Int](repeating: 0, count: maxLength + 1)
        for l in lengths where l > 0 { count[l] += 1 }
        var next = [Int](repeating: 0, count: maxLength + 2)
        var code = 0
        if maxLength > 0 {
            for bits in 1...maxLength {
                code = (code + count[bits - 1]) << 1
                next[bits] = code
            }
        }
        var codes = [UInt32](repeating: 0, count: lengths.count)
        for (symbol, length) in lengths.enumerated() where length > 0 {
            var c = next[length]
            next[length] += 1
            var reversed = 0
            for _ in 0..<length {
                reversed = reversed << 1 | (c & 1)
                c >>= 1
            }
            codes[symbol] = UInt32(reversed)
        }
        return codes
    }

    struct BitWriter {
        var bytes: [UInt8] = []
        var buffer: UInt64 = 0
        var count = 0

        @inline(__always) mutating func write(_ value: UInt32, bits: Int) {
            buffer |= UInt64(value) << UInt64(count)
            count += bits
            while count >= 8 {
                bytes.append(UInt8(truncatingIfNeeded: buffer))
                buffer >>= 8
                count -= 8
            }
        }

        @inline(__always) mutating func writeCode(_ code: UInt32, length: Int) {
            write(code, bits: length)
        }

        mutating func alignToByte() {
            if count > 0 {
                bytes.append(UInt8(truncatingIfNeeded: buffer))
                buffer = 0
                count = 0
            }
        }
    }
}
