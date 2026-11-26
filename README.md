# Paper Reader

macOS 原生（SwiftUI + PDFKit）论文阅读器：粘贴 arXiv 链接 → 自动下载 PDF 与 LaTeX 源码 → 用 Codex 翻译源码并用 XeLaTeX 重新编译成**保留原版式的中文 PDF** → AI 精读总结 → 针对论文的 Codex 对话（可选模型与思考强度）→ 分类 / 标签 / 高亮 / 笔记。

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
3. 拷贝 `Paper Reader.app`（首次打开如被拦截：右键 → 打开，或 `xattr -cr "Paper Reader.app"`）。

app 会从登录 shell 读取 PATH 与 HTTPS_PROXY，因此通过 nvm 安装的 codex、终端里配置的代理都能用。

## 主要功能

- 四种阅读模式：原文 / 中文 PDF / 左右对照（同步滚动）/ 逐段双语（网页渲染，支持公式、图、交叉引用）
- 翻译流水线：展开 `\input` → 按段落切分 → 公式/引用/标签用 `[[Mn]]` 占位符保护 → 术语表 → 并发批量翻译 → 校验与重试 → 编译；编译出错时自动把出错段落回退为原文再编译
- AI 精读（创新点、方法、实验、局限、术语、阅读建议），流式输出
- 论文对话：模型与思考强度来自 Codex 的模型列表，可联网搜索，PDF 中右键「问 Codex」
- 文献管理：分类、标签、阅读状态、收藏、评分、搜索、arXiv 搜索、BibTeX、本地 PDF 导入、剪贴板检测
- 标注：高亮 / 下划线 / 批注（存为 JSON，不修改 PDF），可导出到 Markdown 笔记

文献库默认在 `~/Documents/PaperReader Library`，每篇论文一个文件夹，可放到 iCloud Drive 同步。

## 调试工具

```bash
swift build --product prtool
.build/debug/prtool fetch https://arxiv.org/abs/2610.39302 /tmp/p
.build/debug/prtool segment /tmp/p
.build/debug/prtool build /tmp/p --fake      # 不调用模型，只测排版
.build/debug/prtool translate /tmp/p --effort low
```
