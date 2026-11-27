// 统计 GIF 每秒占多少字节（调体积时用）：gifstat <file.gif>
import Foundation
// 统计 GIF 每帧（图像块）的字节数和显示时刻
let d = try! Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
let b = [UInt8](d)
var i = 13 + 768
var t = 0.0, delay = 0.0
var rows: [(Double, Int, Int, Int)] = []
while i < b.count {
    if b[i] == 0x21 {
        let label = b[i + 1]
        if label == 0xF9 { delay = Double(Int(b[i + 4]) | Int(b[i + 5]) << 8) / 100 }
        i += 2
        while b[i] != 0 { i += Int(b[i]) + 1 }
        i += 1
    } else if b[i] == 0x2C {
        let w = Int(b[i + 5]) | Int(b[i + 6]) << 8, h = Int(b[i + 7]) | Int(b[i + 8]) << 8
        let start = i
        i += 10 + 1
        while b[i] != 0 { i += Int(b[i]) + 1 }
        i += 1
        rows.append((t, i - start, w, h))
        t += delay
    } else { break }
}
// 每秒汇总
var buckets: [Int: Int] = [:]
for r in rows { buckets[Int(r.0), default: 0] += r.1 }
for s in buckets.keys.sorted() { print(String(format: "%3ds  %6.0f KB", s, Double(buckets[s]!) / 1000)) }
