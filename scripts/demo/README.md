# 演示动图

README 里的演示动图（`docs/media/zh/*.gif`、`docs/media/en/*.gif`）由这里的脚本生成：真实运行一份演示版 App，录下窗口，再用代码加上镜头推拉、光标、字幕和剪辑。

```bash
scripts/demo/make_demo.sh                    # 全部：构建 → 预置论文 → 录制四个场景 → 合成中英文两套动图
scripts/demo/make_demo.sh record translate   # 只重录一个场景（import / translate / compare / radar）
scripts/demo/make_demo.sh render             # 只用已有录像重新合成（改了字幕、剪辑、镜头、光标之后）
scripts/demo/make_demo.sh render radar       # 只合成一个场景
```

## 需要什么

- 和平常编译一样的 Command Line Tools；Codex 已登录（翻译、领域精选要用），装好 TeX。
- 运行脚本的终端要有「屏幕录制」权限（系统设置 → 隐私与安全性 → 屏幕与系统录音）。录完可以关掉。
- 能访问 arXiv。全部录一遍大约 10 分钟（主要是下载论文和 Codex 翻译），会用掉一次翻译和一次领域精选的 Codex 额度。

## 它做了什么

1. **构建演示版 App**：带 `DEMO` 编译开关（`Sources/PaperReader/App/DemoDirector.swift` 只在这时编进去，平常打包的 App 里没有），Bundle ID 是 `app.paperreader.demo`，固定浅色外观，装在 `build/demo/app/`。
2. **独立的数据**：演示版用 `build/demo/home/` 作主目录（`CFFIXED_USER_HOME`），设置、文献库都在里面，不碰你平常的文献库。Codex 直接用你已登录的账号（只建了一个指向 `~/.codex` 的链接）。
3. **自动演示**：`PR_DEMO=<场景>` 启动后，演示脚本把窗口固定为 1440×900 点，等录制开始后按步骤操作（输入链接、点添加、开始翻译、切换阅读模式、平滑滚动、搜索近期精选……），每一步的时间写进 `events.jsonl`。
4. **录制**：`tools/recorder.swift` 用 ScreenCaptureKit 只录这个窗口（2 倍像素、不含光标），存为 `build/demo/scenes/<场景>/rec.mp4`。
5. **合成**：`tools/compose` 按 `scenes/<场景>.json` 剪辑并合成，写出 GIF（自带的帧间差分编码器，只存每帧变化的区域）；`--map scenes/captions.en.json` 生成英文字幕版。高清 MP4 写在 `build/demo/out/`。

## 剧本（scenes/*.json）

坐标都是窗口的「点」（1440×900，录像是 2 倍像素）；时间写秒数，或者 `events.jsonl` 里的事件名加偏移，例如 `"click:add+0.5"`。

| 字段 | 作用 |
| --- | --- |
| `segments` | 保留的片段 `{from, to}`，其余剪掉；相邻片段不连续时自动淡入淡出。`keep: 0.2` 表示只留开头 0.2 秒；`gifFps` 给滚动这类整屏变化的片段降帧率 |
| `camera` | 镜头关键帧 `{at, center, zoom, dur}`：从 `at` 开始用 `dur` 秒平滑推到 `center`、放大 `zoom` 倍（1 = 看到整个 `view`） |
| `view` | 镜头拉到最远时看到的范围，默认整个窗口（对照阅读只取右侧阅读区） |
| `cursor` | 光标起点和关键帧 `{at, pos, click, lead}`：在 `at` 时刻到达 `pos`（提前 `lead` 秒开始沿弧线移动），`click` 时画按下和波纹 |
| `captions` | 窗口下方的步骤字幕 `{from, to, text}`，按顺序自动编号 |
| `width`、`gifFps`、`moveFps`、`transition`、`finalHold`、`loopFade` | 画布宽度、帧率、镜头移动时的采样帧率、剪辑淡入淡出、结尾停留、淡回第一帧的时长 |

改了界面布局或演示脚本的步骤之后，用 `build/demo/bin/compose frames <rec.mp4> <输出目录> <秒数…>` 导出录像在某些时刻的画面，对照着调整坐标和时间；`build/demo/bin/gifstat <file.gif>` 可以看每秒占多少字节，用来控制动图体积（每个最好在 6 MB 以内）。
