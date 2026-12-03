# 演示动图和截图

README 里的动图（`docs/media/zh/*.avif`、`docs/media/en/*.avif`）和截图（`docs/media/*.webp`）由这里的脚本生成：真实运行一份演示版 App，录下窗口，再用代码加上剪辑、镜头、光标、字幕和装裱。

```bash
scripts/demo/make_demo.sh                    # 全部：构建 → 准备示例文献库 → 录制 → 合成
scripts/demo/make_demo.sh record read        # 只重录一个场景
scripts/demo/make_demo.sh render             # 用已有录像重新合成（改了字幕、剪辑、镜头之后）
scripts/demo/make_demo.sh render read stills # 只合成一张动图和全部截图
```

## 需要什么

- 和平常编译一样的 Command Line Tools；Codex 已登录，装好 TeX。
- 带 AVIF 的 Pillow（11.3 以上）：`python3 -m pip install 'pillow>=11.3'`。系统的 `python3` 没有时会试 Codex 自带的那份，也可以用 `PYTHON=` 指定。
- 运行脚本的终端要有「屏幕录制」权限（系统设置 → 隐私与安全性 → 屏幕与系统录音）。录完可以关掉。
- 能访问 arXiv。示例文献库约 20 篇，下载排队进行，第一次要等一阵。
- 会用掉一些 Codex 额度：翻译、精读一篇论文，问一个问题，搜索一次近期精选。

## 它做了什么

1. **构建演示版 App**：带 `DEMO` 编译开关，`DemoDirector.swift` 和 `DemoScenes.swift` 只在这时编进去，平常打包的 App 里没有。Bundle ID 是 `app.paperreader.demo`，装在 `build/demo/app/`。
2. **独立的数据**：演示版用 `build/demo/home/` 作主目录（`CFFIXED_USER_HOME`），设置和文献库都在里面，不碰你平常的文献库。Codex 直接用你已登录的账号（只建了一个指向 `~/.codex` 的链接）。文献库里都是公开的经典论文。
3. **自动演示**：`PR_DEMO=<场景>` 启动后，把窗口固定为 1280×800 点，布置好界面，等录制开始后按步骤操作。每一步的时间写进 `events.jsonl`；虚拟指针的位置写进 `pointer.jsonl`，同时把移动事件发给界面，所以悬停效果和后来画上去的光标是同步的。
4. **录制**：`tools/recorder.swift` 用 ScreenCaptureKit 只录这个 App 的窗口（2 倍像素、不含光标），存为 `build/demo/scenes/<场景>/rec.mp4`。
5. **合成**：`tools/compose.swift` 按 `scenes/<动图>.json` 剪掉等待，加镜头、光标和字幕，装裱在宣纸底上；`--map scenes/captions.en.json` 换成英文字幕。
6. **编码**：`tools/encode.py` 写成 AVIF 动图（AV1 有帧间压缩，同样清楚时比 GIF 小得多）。每张动图另存一张 WebP 静态图，给不支持 AVIF 或开了「减弱动态效果」的浏览器。

| 场景（`DemoScenes.swift`） | 动图 |
| --- | --- |
| `import`（同时录下翻译，剪成两张；要最先录，后面的场景用到它的中文 PDF） | `import`、`translate` |
| `home`、`compare`、`read`、`chat`、`find`、`radar` | 同名 |
| `stars`（深色外观） | `stars` |
| `stills` | `scenes/stills.json` 里的几张截图 |

## 动图的描述（scenes/*.json）

坐标都是窗口的「点」，原点在左上角。时间写秒数，或者 `events.jsonl` 里的事件名加偏移，例如 `"click:add+0.5"`；`begin`、`finish` 是录像的开头和结尾。

| 字段 | 作用 |
| --- | --- |
| `scene` | 用哪个场景的录像 |
| `segments` | 保留的片段 `{from, to}`，其余剪掉；相邻片段不连续时自动淡入淡出。`keep: 0.2` 表示只留开头 0.2 秒 |
| `camera` | 镜头关键帧 `{at, center, zoom, dur}`：从 `at` 开始用 `dur` 秒平滑推到 `center`、放大 `zoom` 倍（1 = 看到整个 `view`） |
| `view` | 镜头拉到最远时看到的范围，默认整个窗口 |
| `captions` | 窗口下方的字幕 `{from, to, text}`，按顺序盖上「一、二、三」的印；英文对照写在 `captions.en.json` |
| `width`、`fps`、`transition`、`finalHold`、`loopFade` | 画布宽度、帧率、剪辑处淡入淡出、结尾停留、淡回第一帧的时长 |

截图写在 `scenes/stills.json`：每张用几个时刻的画面（`shots`），可以裁一块（`crop`）、排成几列（`columns`）、盖上印（`labels`），或用 `"layout": "split"` 把两张斜着拼在一起。

## 检查和调整

```bash
build/demo/bin/compose sheet read out.png 1            # 录像每秒一格的总览图，并打印每个事件的时刻
build/demo/bin/compose frames read out click:peek+0.5  # 导出某些时刻的画面，用来定坐标
python3 scripts/demo/tools/encode.py info docs/media/zh/*.avif           # 尺寸、帧数、时长、大小
python3 scripts/demo/tools/encode.py sheet docs/media/zh/read.avif out.png   # 成品每秒一格
```

- 每张动图最好在 4 MB 以内：缩短滚动和整屏变化的片段最有效。
- 编码时每 60 帧有一个关键帧。Safari 显示每一帧都从前一个关键帧重新解起，整段只有一个关键帧时，十几秒的动图会越放越慢。Pillow 不能设置关键帧间隔，所以 `encode.py` 分段编码，再接成一个文件。
