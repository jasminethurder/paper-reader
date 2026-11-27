import Foundation

/// 小体积 GIF 编码器：全局调色板（中位切分）+ 帧间差分（只写变化的矩形，未变像素用透明色）+ LZW
final class GIF89 {
    let w: Int, h: Int
    var palette = [UInt8](repeating: 0, count: 768)
    var lut = [UInt8](repeating: 0, count: 1 << 18)   // 6 位 RGB → 调色板下标
    let transparent: UInt8 = 255
    var out = Data()
    var prev: [UInt8]?
    var pending: (x: Int, y: Int, w: Int, h: Int, idx: [UInt8])?
    var pendingStart = 0.0
    var clock = 0.0
    var frames = 0

    init(width: Int, height: Int) { w = width; h = height }

    // MARK: 调色板

    var hist = [UInt32](repeating: 0, count: 1 << 18)
    func sample(_ rgba: UnsafePointer<UInt8>, bytesPerRow: Int) {
        for y in Swift.stride(from: 0, to: h, by: 2) {
            let row = rgba + y * bytesPerRow
            for x in Swift.stride(from: 0, to: w, by: 2) {
                let p = row + x * 4
                hist[(Int(p[0]) >> 2) << 12 | (Int(p[1]) >> 2) << 6 | Int(p[2]) >> 2] &+= 1
            }
        }
    }

    func buildPalette() {
        struct Box { var items: [(Int, UInt32)] }
        var boxes = [Box(items: hist.enumerated().compactMap { $0.element > 0 ? ($0.offset, $0.element) : nil })]
        func comps(_ c: Int) -> (Int, Int, Int) { (c >> 12 & 63, c >> 6 & 63, c & 63) }
        func score(_ b: Box) -> Double {
            guard b.items.count > 1 else { return -1 }
            var lo = [63, 63, 63], hi = [0, 0, 0]; var n = 0.0
            for (c, k) in b.items { let v = comps(c); let a = [v.0, v.1, v.2]; for i in 0..<3 { lo[i] = min(lo[i], a[i]); hi[i] = max(hi[i], a[i]) }; n += Double(k) }
            let r = Double((0..<3).map { hi[$0] - lo[$0] }.max()!)
            return r * sqrt(n)
        }
        while boxes.count < 255 {
            guard let (bi, s) = boxes.enumerated().map({ ($0.offset, score($0.element)) }).max(by: { $0.1 < $1.1 }), s > 0 else { break }
            let b = boxes[bi]
            var lo = [63, 63, 63], hi = [0, 0, 0]
            for (c, _) in b.items { let v = comps(c); let a = [v.0, v.1, v.2]; for i in 0..<3 { lo[i] = min(lo[i], a[i]); hi[i] = max(hi[i], a[i]) } }
            let axis = (0..<3).max { hi[$0] - lo[$0] < hi[$1] - lo[$1] }!
            let sorted = b.items.sorted { let a = comps($0.0), c = comps($1.0); return [a.0, a.1, a.2][axis] < [c.0, c.1, c.2][axis] }
            let total = sorted.reduce(0.0) { $0 + Double($1.1) }
            var acc = 0.0; var cut = 1
            for (i, it) in sorted.enumerated() { acc += Double(it.1); if acc >= total / 2 { cut = max(1, min(sorted.count - 1, i + 1)); break } }
            boxes[bi] = Box(items: Array(sorted[..<cut]))
            boxes.append(Box(items: Array(sorted[cut...])))
        }
        var pal: [(Int, Int, Int)] = []
        for b in boxes {
            var r = 0.0, g = 0.0, bl = 0.0, n = 0.0
            for (c, k) in b.items { let v = comps(c); let kk = Double(k); r += Double(v.0) * kk; g += Double(v.1) * kk; bl += Double(v.2) * kk; n += kk }
            pal.append((Int((r / n) * 255 / 63 + 0.5), Int((g / n) * 255 / 63 + 0.5), Int((bl / n) * 255 / 63 + 0.5)))
        }
        while pal.count < 255 { pal.append((0, 0, 0)) }
        for (i, c) in pal.enumerated() { palette[i * 3] = UInt8(c.0); palette[i * 3 + 1] = UInt8(c.1); palette[i * 3 + 2] = UInt8(c.2) }
        // 6 位颜色 → 最近的调色板颜色
        for c in 0..<(1 << 18) {
            let r = (c >> 12 & 63) * 255 / 63, g = (c >> 6 & 63) * 255 / 63, b = (c & 63) * 255 / 63
            var best = 0, bd = Int.max
            for (i, p) in pal.enumerated() {
                let dr = r - p.0, dg = g - p.1, db = b - p.2
                let d = 3 * dr * dr + 4 * dg * dg + 2 * db * db
                if d < bd { bd = d; best = i }
            }
            lut[c] = UInt8(best)
        }
        hist = []
        writeHeader()
    }

    // MARK: 写文件

    func writeHeader() {
        out.append(contentsOf: Array("GIF89a".utf8))
        out.append(contentsOf: le16(w) + le16(h) + [0xF7, 0, 0])
        out.append(contentsOf: palette)
        out.append(contentsOf: [0x21, 0xFF, 0x0B] + Array("NETSCAPE2.0".utf8) + [0x03, 0x01, 0x00, 0x00, 0x00])
    }

    func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)] }

    /// 加一帧（RGBA，显示 duration 秒）
    func add(_ rgba: UnsafePointer<UInt8>, bytesPerRow: Int, duration: Double) {
        var idx = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            let row = rgba + y * bytesPerRow
            for x in 0..<w {
                let p = row + x * 4
                idx[y * w + x] = lut[(Int(p[0]) >> 2) << 12 | (Int(p[1]) >> 2) << 6 | Int(p[2]) >> 2]
            }
        }
        defer { clock += duration }
        guard let prev else {
            pending = (0, 0, w, h, idx); pendingStart = clock; self.prev = idx; return
        }
        // 变化区域
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            let o = y * w
            for x in 0..<w where idx[o + x] != prev[o + x] {
                if x < minX { minX = x }; if x > maxX { maxX = x }
                if y < minY { minY = y }; if y > maxY { maxY = y }
            }
        }
        if maxX < 0 { return }   // 与上一帧相同：延长上一帧
        flush(until: clock)
        let rw = maxX - minX + 1, rh = maxY - minY + 1
        var sub = [UInt8](repeating: transparent, count: rw * rh)
        for y in 0..<rh {
            for x in 0..<rw {
                let i = (minY + y) * w + minX + x
                if idx[i] != prev[i] { sub[y * rw + x] = idx[i] }
            }
        }
        pending = (minX, minY, rw, rh, sub)
        pendingStart = clock
        self.prev = idx
    }

    /// 当前帧再多显示一会儿（跳过的帧）
    func extend(_ duration: Double) { clock += duration }

    func flush(until end: Double) {
        guard let f = pending else { return }
        let delay = max(2, Int((end * 100).rounded()) - Int((pendingStart * 100).rounded()))
        out.append(contentsOf: [0x21, 0xF9, 0x04, 0x05] + le16(delay) + [transparent, 0x00])
        out.append(0x2C)
        out.append(contentsOf: le16(f.x) + le16(f.y) + le16(f.w) + le16(f.h) + [0x00])
        out.append(8)
        let codes = lzw(f.idx)
        var i = 0
        while i < codes.count {
            let n = min(255, codes.count - i)
            out.append(UInt8(n)); out.append(contentsOf: codes[i..<(i + n)]); i += n
        }
        out.append(0)
        frames += 1
        pending = nil
    }

    func finish(to url: URL, hold: Double) {
        flush(until: clock + hold)
        out.append(0x3B)
        do { try out.write(to: url) } catch { FileHandle.standardError.write("写入 \(url.path) 失败：\(error)\n".data(using: .utf8)!); exit(1) }
    }

    // MARK: LZW（与 gif.h 相同的码长规则）

    func lzw(_ data: [UInt8]) -> [UInt8] {
        let minCode = 8, clear = 256
        var codeSize = minCode + 1
        var maxCode = clear + 1
        var tree = [UInt16](repeating: 0, count: 4096 * 256)
        var bytes: [UInt8] = []; bytes.reserveCapacity(data.count / 2)
        var bitBuf: UInt32 = 0, bitCount = 0
        func emit(_ code: Int, _ size: Int) {
            bitBuf |= UInt32(code) << UInt32(bitCount); bitCount += size
            while bitCount >= 8 { bytes.append(UInt8(bitBuf & 0xFF)); bitBuf >>= 8; bitCount -= 8 }
        }
        emit(clear, codeSize)
        var cur = -1
        for b in data {
            let v = Int(b)
            if cur < 0 { cur = v; continue }
            let nxt = Int(tree[cur * 256 + v])
            if nxt != 0 { cur = nxt; continue }
            emit(cur, codeSize)
            maxCode += 1
            tree[cur * 256 + v] = UInt16(maxCode)
            if maxCode >= (1 << codeSize) { codeSize += 1 }
            if maxCode == 4095 {
                emit(clear, codeSize)
                for i in 0..<tree.count { tree[i] = 0 }
                codeSize = minCode + 1
                maxCode = clear + 1
            }
            cur = v
        }
        if cur >= 0 {
            emit(cur, codeSize)
            // 解码器读到最后一个码时也会加一个表项，码长可能随之增加
            maxCode += 1
            if maxCode >= (1 << codeSize) && codeSize < 12 { codeSize += 1 }
        }
        emit(clear + 1, codeSize)
        if bitCount > 0 { bytes.append(UInt8(bitBuf & 0xFF)) }
        return bytes
    }
}
