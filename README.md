# Paper Reader

**简体中文** · [English](README.en.md)

macOS 原生（SwiftUI + PDFKit）论文阅读器：粘贴 arXiv 链接 → 自动下载 PDF 与 LaTeX 源码 → 用 Codex 翻译源码并用 XeLaTeX 重新编译成**保留原版式的中文 PDF** → AI 精读总结 → 针对论文的 Codex 对话（可选模型与思考强度）→ 分类 / 标签 / 高亮 / 笔记。

## 演示

> 以下动图都是 App 的真实录屏，等待下载、翻译的部分剪掉了。动图由 [scripts/demo](scripts/demo) 里的脚本自动录制、合成。

### 一键导入

粘贴 arXiv 链接，自动下载 PDF 和 LaTeX 源码，下载完就能读。

![一键导入：粘贴 arXiv 链接，自动下载 PDF 与 LaTeX 源码](docs/media/zh/import.gif)

### 一键翻译

Codex 翻译 LaTeX 源码后用 XeLaTeX 重新编译，得到保留原版式、公式和图表的中文 PDF。这篇 15 页的论文共 88 段，翻译用了约 1 分钟。

![一键翻译：开始翻译，约 1 分钟后得到排版完整的中文 PDF](docs/media/zh/translate.gif)

### 对照阅读

「对照」把原文和中文 PDF 左右并排，按段落对齐滚动；「双语」逐段中英对照。

![对照阅读：左右对照按段落对齐滚动，以及逐段双语视图](docs/media/zh/compare.gif)

### 领域追踪

为你关注的研究方向搜索最近的论文、官方博客和新模型，由 Codex 挑出值得读的，写好中文标题、一句话总结和推荐理由。

![领域追踪：搜索近期精选，查看 AI 推荐理由](docs/media/zh/radar.gif)

## 构建

```bash
./scripts/build_app.sh            # 生成 build/Paper Reader.app
./scripts/build_app.sh universal  # 同时支持 Apple Silicon 与 Intel
```

需要 Xcode Command Line Tools（Swift 5.10+），macOS 14 及以上。只装了 Command Line Tools 时，脚本会自动改用其中较旧的 macOS SDK（macOS 27 SDK 的 SwiftUI 需要 Xcode 自带的宏插件）。

## 测试

```bash
# 只装了 Command Line Tools 时需要指定 SDK 与 Swift Testing 插件路径；装了 Xcode 直接 swift test 即可
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk swift test \
  -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
```

## 在其它 Mac 上使用

1. 安装并登录 Codex CLI：`npm install -g @openai/codex && codex login`
2. （推荐）安装 TeX：`brew install --cask mactex-no-gui`；或在 app 设置 → 排版 中一键安装 Tectonic。没有 TeX 时只生成逐段双语网页视图。
3. 拷贝 `Paper Reader.app`，或从 [Releases](https://github.com/jasminethurder/paper-reader/releases) 下载（同时支持 Apple 芯片与 Intel）。首次打开如被拦截：运行 `xattr -cr "Paper Reader.app"`，或在「系统设置 → 隐私与安全性」中点「仍要打开」。

app 会从登录 shell 读取 PATH 与 HTTPS_PROXY，因此通过 nvm 安装的 codex、终端里配置的代理都能用。

## 主要功能

- 四种阅读模式：原文 / 中文 PDF / 左右对照 / 逐段双语（网页渲染，支持公式、图、交叉引用）
- 左右对照按段落对齐：用翻译单元在两份 PDF 中定位段落开头，滚动时在段落之间插值（双栏排版也可用）；点击一侧的段落，另一侧对应段落会闪一下
- PDF 阅读：目录与缩略图侧栏、跳到指定页、点链接后一键返回、鼠标停在引用 / 图表 / 公式链接上弹出目标位置预览、查找（计数、上一个 / 下一个）
- 划词翻译浮窗跟随选中位置，可开启「选中即翻译」；批注在标注旁弹出小窗编辑
- 自动保存阅读位置（精确到页内位置，双语视图也会记住），列表中显示阅读进度
- 可在新窗口中打开论文（双击列表行或右键），两篇对着看
- 网页导入：粘贴技术报告、博客等网页链接，提取正文（标题、作者、日期、章节、图片、视频与交互图表链接、表格、BibTeX），排成原文 PDF；翻译后生成同样版式的中文 PDF 与逐段双语对照，对照模式同样按段落对齐。链接本身是 PDF、或网页提供了论文 PDF / arXiv 版本时，直接用论文本身
- 网页导入的论文多两种阅读模式：「网页」在 app 内打开原网站（交互图表、视频都能用，需要联网）；「网页翻译」在原网页每段下面插入译文，可切换中英对照 / 仅中文
- 领域追踪：侧边栏「领域追踪」里放你关注的研究方向（默认三个：具身智能 Agent、VLA / 世界动作模型、大模型前沿，可增删改关键词、arXiv 分类、订阅源）。点「搜索近期精选」从 arXiv、Hugging Face 每日论文（带点赞数）、官方博客 RSS、HF 机构新模型（DeepSeek、Kimi、Qwen 等）、没有 RSS 的新闻页（如 Anthropic，用 sitemap 取日期）找最近的内容，由 Codex 挑出值得读的并写中文标题、一句话和推荐理由（可联网补充新模型发布）；没有 Codex 时按关键词、热度、新鲜度排序。每条可「加入文献库」「加入并翻译」「稍后读」「不感兴趣」（之后不再推荐）。「领域综述」根据文献库里这个方向的论文和近期精选，梳理技术路线、最新进展、你的阅读覆盖情况和接下来值得读的工作
- arXiv 接口被拒（HTTP 403 / 429）时：停 30 分钟不再请求，期间领域追踪改用 [OpenAlex](https://openalex.org) 和 arXiv 官方 RSS，搜索框改用 OpenAlex，添加论文改从摘要页取元数据；到时间自动恢复。平时所有接口请求排队进行、间隔 3 秒以上。只有用到备用来源时才会把检索词发给 OpenAlex，不带账号和邮箱
- 翻译流水线：展开 `\input` → 按段落切分 → 公式/引用/标签用 `[[Mn]]` 占位符保护 → 术语表 → 并发批量翻译 → 校验与重试 → 编译；编译出错时自动把出错段落回退为原文再编译
- AI 精读（创新点、方法、实验、局限、术语、阅读建议），流式输出
- 论文对话：模型与思考强度来自 Codex 的模型列表，可联网搜索，PDF 中右键「问 Codex」
- 文件夹：可以嵌套；「全部论文」按文件夹分段显示（也可按年份、阅读状态、arXiv 分类分组），点标题收起。把论文拖到文件夹就是移动，按住 ⌥ 则同时放入；移动和删除文件夹都可撤销，删除文件夹不会删论文
- 自动归类：Codex 根据标题和摘要给未归类（或选中）的论文建议文件夹，优先用已有的；可以先写要求（如「按方法分」），预览、修改后点「应用」才生效，可整体撤销
- 文献管理：标签、阅读状态、收藏、评分、搜索、arXiv 搜索、BibTeX、本地 PDF 导入、剪贴板检测
- 列表筛选（年份、阅读状态、是否已翻译、评分、收藏），搜索词 + 筛选可存为侧边栏中的智能分类
- 翻译队列：限制同时翻译的篇数（设置 → 翻译），其余排队；任务中心可暂停 / 继续、调整顺序，失败的任务可一键重试
- 标注：高亮 / 下划线 / 批注（存为 JSON，不修改 PDF），可导出到 Markdown 笔记
- 笔记：编辑 / 分屏 / 预览，预览中的「第 N 页」可点击跳回 PDF

### 快捷键

| 操作 | 快捷键 |
| --- | --- |
| 切换阅读模式（原文 / 中文 / 对照 / 双语；网页导入的论文还有 网页 / 网页翻译） | ⌘1 – ⌘4（⌘5、⌘6） |
| 跳到指定页 | ⌘L |
| 返回 / 前进（点链接、目录跳转之后） | ⌘[ / ⌘] |
| 目录与缩略图 | ⌥⌘T |
| 翻页 / 小步滚动（PDF 获得焦点时） | 空格、⇧空格 / J、K |
| 查找、下一个、上一个 | ⌘F、⌘G、⇧⌘G |
| 高亮、划词翻译 | ⇧⌘H、⇧⌘Y |
| 在新窗口中打开 | ⌥⌘O |

文献库默认在 `~/Documents/PaperReader Library`，每篇论文一个文件夹，可放到 iCloud Drive 同步。

## 调试工具

```bash
swift build --product prtool
.build/debug/prtool fetch https://arxiv.org/abs/2610.39302 /tmp/p
.build/debug/prtool segment /tmp/p
.build/debug/prtool build /tmp/p --fake      # 不调用模型，只测排版
.build/debug/prtool rebuild /tmp/p           # 只重新编译中文 PDF（不重新翻译）
.build/debug/prtool translate /tmp/p --effort low
.build/debug/prtool align /tmp/p             # 对照模式的段落对齐（需要 original.pdf 与 translated.pdf）
.build/debug/prtool radar vla --days 14      # 领域追踪：抓取并按规则排序（vla / llm / agentic，--posts 只看文章与新模型，--prompt 打印 AI 精选提示词）
.build/debug/prtool organize <文献库目录>       # 自动归类试运行：只打印 Codex 给未归类论文的方案，不改动文献库（--prompt 只看提示词）
scripts/demo/make_demo.sh                    # 重新录制、合成 README 里的演示动图（说明见 scripts/demo/README.md）
```

## 许可证

[MIT](LICENSE)。内置的 KaTeX（`Resources/web/vendor/katex`）使用其自带的 MIT 许可证。
