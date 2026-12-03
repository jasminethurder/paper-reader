#!/usr/bin/env python3
"""把 compose 的输出编码成 README 用的图（要带 AVIF 的 Pillow，11.3 以上）。

  compose render scene.json | encode.py anim out.avif [--quality 50] [--gop 60]
                                                       动图：AV1 有帧间压缩，滚动和镜头移动也小而清楚
  encode.py still in.png out.webp [--width 1600]       静态图
  encode.py info file.avif…                            尺寸、帧数、关键帧数、时长、大小
  encode.py sheet file.avif out.png [间隔秒]            总览图，检查成品用
"""
import io
import json
import os
import struct
import sys

from PIL import Image


# 动图分段编码，每段开头是一个关键帧，最后接成一个文件。
# Safari 显示每一帧都从前一个关键帧重新解起：Pillow 整段只给一个关键帧，十几秒的动图会越放越慢。

class Reader:
    """标准输入里的帧流：一行 JSON 头，之后每帧是 4 字节毫秒数 + RGB 数据。往前多读两帧，好知道后面还有没有"""

    def __init__(self, stream):
        self.stream = stream
        head = json.loads(stream.readline())
        self.size = (head["w"], head["h"])
        self.ahead = []
        self.fill()

    def fill(self):
        n = self.size[0] * self.size[1] * 3
        while len(self.ahead) < 3:
            head = self.stream.read(4)
            data = self.stream.read(n) if len(head) == 4 else b""
            if len(data) < n:
                return
            self.ahead.append((struct.unpack("<I", head)[0], data))

    def take(self):
        one = self.ahead.pop(0)
        self.fill()
        return one


class Part(Image.Image):
    """一段帧，装成一张多帧图片：Pillow 每次 seek 才取下一帧，不用把所有帧放进内存"""

    is_animated = True

    def __init__(self, reader, most):
        super().__init__()
        self.reader, self.most, self.index = reader, most, -1
        self.advance()

    def advance(self):
        left = len(self.reader.ahead)
        if left == 0 or (self.index + 1 >= self.most and left > 1):      # 只剩一帧时并进这一段：单独一帧会存成静态图
            raise EOFError
        self.ms, data = self.reader.take()
        one = Image.frombytes("RGB", self.reader.size, data)
        self.im, self._mode, self._size = one.im, "RGB", self.reader.size
        self.index += 1

    def seek(self, frame):
        if frame > self.index:      # 只能往前；保存结束时归位到 0，不用管
            self.advance()

    def tell(self):
        return max(0, self.index)


class Durations(list):
    """每一帧显示多久：读到哪一帧就给哪一帧的"""

    def __init__(self, part):
        super().__init__()
        self.part = part

    def __getitem__(self, _):
        return self.part.ms


def boxes(d, a=0, b=None):
    """a 到 b 之间的盒子：类型、内容开头、结尾"""
    b = len(d) if b is None else b
    while a < b:
        n, kind = struct.unpack(">I4s", d[a:a + 8])
        head = 8
        if n == 1:
            n, head = struct.unpack(">Q", d[a + 8:a + 16])[0], 16
        n = n or b - a
        yield kind.decode("latin1"), a + head, a + n
        a += n


def find(d, *path):
    a, b = 0, len(d)
    for kind in path:
        a, b = next((x, y) for k, x, y in boxes(d, a, b) if k == kind)
    return d[a:b]


TABLE = ("moov", "trak", "mdia", "minf", "stbl")


def samples(d):
    """一个动图文件里的各帧数据和显示毫秒数"""
    sizes, where, times = find(d, *TABLE, "stsz"), find(d, *TABLE, "stco"), find(d, *TABLE, "stts")
    same, count = struct.unpack(">II", sizes[4:12])
    sizes = [same] * count if same else struct.unpack(f">{count}I", sizes[12:])
    assert struct.unpack(">I", where[4:8])[0] == 1, "帧数据不是连续的一块"
    at, out = struct.unpack(">I", where[8:12])[0], []
    for n in sizes:
        out.append(d[at:at + n])
        at += n
    each = [ms for i in range(8, len(times), 8) for n, ms in [struct.unpack(">II", times[i:i + 8])] for _ in range(n)]
    assert len(each) == count
    return out, each


def join(parts):
    """把几段动图接成一个：帧数据顺次相连，重写索引，每段第一帧记成关键帧"""
    one = parts[0]
    assert len({find(p, *TABLE, "stsd") for p in parts}) == 1, "各段的编码参数不一样"
    data, times, keys = [], [], []
    for p in parts:
        d, t = samples(p)
        keys.append(len(data) + 1)
        data += d
        times += t
    runs = []
    for ms in times:
        if runs and runs[-1][1] == ms:
            runs[-1][0] += 1
        else:
            runs.append([1, ms])
    total = sum(times)

    def full(*v):
        return struct.pack(f">{len(v) + 1}I", 0, *v)

    def build(start):
        def box(kind, body):
            return struct.pack(">I4s", len(body) + 8, kind.encode("latin1")) + body

        def copy(a, b):
            out = b""
            for kind, x, y in boxes(one, a, b):
                body = one[x:y]
                if kind in ("moov", "trak", "edts", "mdia", "minf", "stbl"):
                    body = copy(x, y)
                elif kind == "elst":
                    assert body[0] == 1
                    body = body[:8] + struct.pack(">Q", total) + body[16:]
                elif kind == "mdhd":
                    assert body[0] == 1
                    body = body[:24] + struct.pack(">Q", total) + body[32:]
                elif kind == "stts":
                    body = full(len(runs), *[v for r in runs for v in r])
                elif kind == "stsc":
                    body = full(1, 1, len(data), 1)
                elif kind == "stsz":
                    body = full(0, len(data), *[len(s) for s in data])
                elif kind == "stco":
                    body = full(1, start)
                elif kind == "stss":
                    body = full(len(keys), *keys)
                elif kind == "meta":      # 静态封面就是第一帧
                    head, i = body[:4], body.index(b"iloc") - 4
                    n = struct.unpack(">I", body[i:i + 4])[0]
                    iloc = body[i:i + n]
                    assert iloc[8:16] == bytes.fromhex("0000000044000001") and len(iloc) == 30
                    body = body[:i] + iloc[:-8] + struct.pack(">II", start, len(data[0])) + body[i + n:]
                    assert body[:4] == head
                elif kind == "mdat":
                    continue
                out += box(kind, body)
            return out
        return copy(0, len(one))

    head = build(0)
    head = build(len(head) + 8)
    body = b"".join(data)
    return head + struct.pack(">I4s", len(body) + 8, b"mdat") + body


def option(name, default):
    return type(default)(sys.argv[sys.argv.index(name) + 1]) if name in sys.argv else default


def anim(out):
    reader, parts = Reader(sys.stdin.buffer), []
    while reader.ahead:
        part, buf = Part(reader, max(2, option("--gop", 60))), io.BytesIO()
        part.save(buf, "AVIF", save_all=True, duration=Durations(part), quality=option("--quality", 50), speed=option("--speed", 5),
                  subsampling=option("--subsampling", "4:4:4"), codec="aom")
        parts.append(buf.getvalue())
    os.makedirs(os.path.dirname(out) or ".", exist_ok=True)
    with open(out, "wb") as f:
        f.write(join(parts))
    info(out)


def still(src, out):
    im = Image.open(src).convert("RGB")
    w = option("--width", im.width)
    if w < im.width:
        im = im.resize((w, round(im.height * w / im.width)), Image.LANCZOS)
    os.makedirs(os.path.dirname(out) or ".", exist_ok=True)
    im.save(out, "WEBP", quality=option("--quality", 90), method=6, use_sharp_yuv=True)
    print(f"{out}: {im.width}×{im.height}, {os.path.getsize(out) / 1e6:.2f} MB")


def walk(path):
    im = Image.open(path)
    t = 0
    for i in range(getattr(im, "n_frames", 1)):
        im.seek(i)
        im.load()
        ms = im.info.get("duration", 0)
        yield t, ms, im
        t += ms


def info(path):
    with open(path, "rb") as f:
        d = f.read()
    im, note = Image.open(path), ""
    if path.endswith(".avif") and getattr(im, "n_frames", 1) > 1:
        _, each = samples(d)
        note = f", {len(each)} 帧, {struct.unpack('>I', find(d, *TABLE, 'stss')[4:8])[0]} 个关键帧, {sum(each) / 1000:.1f} 秒"
    print(f"{path}: {im.width}×{im.height}{note}, {len(d) / 1e6:.2f} MB")


def sheet(path, out, step=1.0):
    cells, due = [], 0.0
    for t, ms, im in walk(path):
        while due < t + ms:
            cells.append(im.convert("RGB").resize((480, round(480 * im.height / im.width)), Image.LANCZOS))
            due += step * 1000
    w, h = cells[0].size
    big = Image.new("RGB", (w * 4, h * ((len(cells) + 3) // 4)), "white")
    for i, c in enumerate(cells):
        big.paste(c, (i % 4 * w, i // 4 * h))
    big.save(out)


if __name__ == "__main__":
    cmd, rest = (sys.argv[1] if len(sys.argv) > 1 else ""), sys.argv[2:]
    if cmd == "anim" and rest:
        anim(rest[0])
    elif cmd == "still" and len(rest) > 1:
        still(rest[0], rest[1])
    elif cmd == "info":
        for p in rest:
            info(p)
    elif cmd == "sheet" and len(rest) > 1:
        sheet(rest[0], rest[1], float(rest[2]) if len(rest) > 2 else 1.0)
    else:
        sys.exit(__doc__)
