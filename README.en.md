# Paper Reader

[简体中文](README.md) · **English**

A native macOS (SwiftUI + PDFKit) paper reader: paste an arXiv link → it downloads the PDF and LaTeX source → Codex translates the source and XeLaTeX recompiles it into a **Chinese PDF that keeps the original layout** → AI close-reading summary → chat with Codex about the paper (choose the model and reasoning effort) → collections / tags / highlights / notes.

> The app's interface is in Simplified Chinese, and it translates papers from English into Chinese. Menu and button names below are given in Chinese with an English gloss.

## Demo

> These are real screen recordings of the app, with the waits for downloads and translation cut out. They are recorded and edited automatically by the scripts in [scripts/demo](scripts/demo).

### One-click import

Paste an arXiv link; the PDF and LaTeX source are downloaded automatically, and you can start reading as soon as they arrive.

![One-click import: paste an arXiv link and the PDF and LaTeX source download automatically](docs/media/en/import.gif)

### One-click translation

Codex translates the LaTeX source and XeLaTeX recompiles it into a Chinese PDF that keeps the original layout, math and figures. This 15-page paper has 88 paragraphs and took about a minute to translate.

![One-click translation: start translating and get a fully typeset Chinese PDF about a minute later](docs/media/en/translate.gif)

### Side-by-side reading

对照 (Side by side) puts the original and Chinese PDFs next to each other and scrolls them paragraph by paragraph; 双语 (Bilingual) shows English and Chinese paragraph by paragraph.

![Side-by-side reading with paragraph-aligned scrolling, and the bilingual view](docs/media/en/compare.gif)

### Research radar

For each research topic you follow, it finds recent papers, official blog posts and new models, and Codex picks the ones worth reading, with a Chinese title, a one-line summary and why it is recommended.

![Research radar: find recent picks and read why each is recommended](docs/media/en/radar.gif)

## Build

```bash
./scripts/build_app.sh            # produces build/Paper Reader.app
./scripts/build_app.sh universal  # Apple Silicon + Intel
```

Requires the Xcode Command Line Tools (Swift 5.10+) and macOS 14 or later. If only the Command Line Tools are installed, the script automatically uses an older macOS SDK from them (SwiftUI in the macOS 27 SDK needs the macro plugins that ship with Xcode).

## Test

```bash
# With only the Command Line Tools, pass the SDK and the Swift Testing plugin path; with Xcode, plain `swift test` works
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk swift test \
  -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
```

## Using it on another Mac

1. Install and log in to the Codex CLI: `npm install -g @openai/codex && codex login`
2. (Recommended) Install TeX: `brew install --cask mactex-no-gui`, or install Tectonic with one click in the app under Settings → 排版 (Typesetting). Without TeX, only the paragraph-by-paragraph bilingual web view is generated.
3. Copy `Paper Reader.app`, or download it from [Releases](https://github.com/jasminethurder/paper-reader/releases) (Apple Silicon and Intel). If macOS blocks it on first launch, run `xattr -cr "Paper Reader.app"`, or click "Open Anyway" in System Settings → Privacy & Security.

The app reads `PATH` and `HTTPS_PROXY` from your login shell, so a codex installed through nvm and a proxy configured in your terminal both work.

## Features

- Four reading modes: original / Chinese PDF / side by side / paragraph-by-paragraph bilingual (rendered as a web page, with math, figures and cross-references)
- Side-by-side mode aligns paragraphs: translation units locate each paragraph's start in both PDFs, and scrolling interpolates between paragraphs (works with two-column layouts too); clicking a paragraph on one side flashes the matching paragraph on the other
- PDF reading: table of contents and thumbnail sidebar, go to page, one-click back after following a link, hover previews for citation / figure / equation links, find (match count, next / previous)
- Selection translation in a popover that follows the selection, with an optional "translate on select"; annotations are edited in a small popover next to the mark
- Reading position is saved automatically (down to the position within a page, including the bilingual view), and reading progress shows in the list
- Open a paper in a new window (double-click a row or use the context menu) to read two papers side by side
- Web import: paste a link to a technical report, blog post or other web page; the article (title, authors, date, sections, images, links to videos and interactive charts, tables, BibTeX) is extracted and typeset as the original PDF. After translation you get a Chinese PDF in the same layout plus the bilingual view, and side-by-side mode aligns paragraphs here too. If the link is itself a PDF, or the page links to the paper's PDF / arXiv version, the paper itself is used
- Web-imported papers get two more reading modes: 网页 (Web) opens the original site inside the app (interactive charts and videos work; needs a network connection), and 网页翻译 (Web translation) inserts the translation under each paragraph of the original page, switchable between bilingual and Chinese only
- Research radar (领域追踪): keep the research directions you follow in the sidebar (three by default: embodied / agentic robotics, VLA / world action models, frontier LLMs; keywords, arXiv categories and feeds are all editable). 搜索近期精选 (Find recent picks) collects recent work from arXiv, Hugging Face daily papers (with upvotes), official blog RSS feeds, new models from HF organizations (DeepSeek, Kimi, Qwen, …) and news pages without RSS (such as Anthropic's, dated via the sitemap); Codex picks what is worth reading and writes a Chinese title, a one-line summary and why it is recommended (optionally searching the web for new model releases). Without Codex, items are ranked by keywords, popularity and recency. Each item can be added to the library, added and translated, saved for later, or dismissed (never recommended again). A topic overview (领域综述) uses the papers on that topic in your library plus the recent picks to map out the main approaches, latest progress, your reading coverage and what to read next
- When the arXiv API refuses requests (HTTP 403 / 429), the app pauses it for 30 minutes and meanwhile uses [OpenAlex](https://openalex.org) and arXiv's official RSS for the research radar, OpenAlex for the search box, and the abstract page for metadata when adding a paper, then switches back automatically. API requests are always queued, one at a time and at least 3 seconds apart. Search terms are sent to OpenAlex only when a fallback is used, without any account or email
- Translation pipeline: expand `\input` → split into paragraphs → protect math / citations / labels with `[[Mn]]` placeholders → glossary → concurrent batch translation → validation and retries → compile; if compilation fails, the paragraphs causing errors are reverted to the original text and it compiles again
- AI close reading (contributions, method, experiments, limitations, terminology, reading tips), streamed as it is written
- Paper chat: models and reasoning effort come from Codex's model list, web search is available, and you can right-click in the PDF to "Ask Codex"
- Folders: nestable; All Papers is split into sections by folder (or by year, reading status or arXiv category), and section headers collapse. Drag a paper onto a folder to move it, or hold ⌥ to add it there as well; moves and folder deletions can be undone, and deleting a folder never deletes papers
- Auto-organize (自动归类): Codex suggests a folder for each unfiled (or selected) paper from its title and abstract, preferring existing folders. You can state how you want them split, then preview and edit the plan; nothing changes until you click 应用 (Apply), and it can be undone in one step
- Library management: tags, reading status, stars, ratings, search, arXiv search, BibTeX, local PDF import, clipboard detection
- List filters (year, reading status, translated or not, rating, starred); a search plus filters can be saved as a smart collection in the sidebar
- Translation queue: limit how many papers translate at once (Settings → 翻译 / Translation); the rest wait in line. The task center can pause / resume and reorder tasks, and retry failed ones with one click
- Annotations: highlight / underline / note (stored as JSON; the PDF is not modified), exportable to Markdown notes
- Notes: edit / split / preview; "第 N 页" (page N) references in the preview link back to the PDF

### Keyboard shortcuts

| Action | Shortcut |
| --- | --- |
| Switch reading mode (original / Chinese / side by side / bilingual; web-imported papers also have Web / Web translation) | ⌘1 – ⌘4 (⌘5, ⌘6) |
| Go to page | ⌘L |
| Back / forward (after following a link or a TOC entry) | ⌘[ / ⌘] |
| Table of contents and thumbnails | ⌥⌘T |
| Page down / up, small scroll steps (when the PDF has focus) | Space, ⇧Space / J, K |
| Find, next, previous | ⌘F, ⌘G, ⇧⌘G |
| Highlight, translate selection | ⇧⌘H, ⇧⌘Y |
| Open in new window | ⌥⌘O |

The library lives in `~/Documents/PaperReader Library` by default, one folder per paper; you can put it in iCloud Drive to sync it.

## Debugging tools

```bash
swift build --product prtool
.build/debug/prtool fetch https://arxiv.org/abs/2610.39302 /tmp/p
.build/debug/prtool segment /tmp/p
.build/debug/prtool build /tmp/p --fake      # no model calls, typesetting only
.build/debug/prtool rebuild /tmp/p           # recompile the Chinese PDF only (no retranslation)
.build/debug/prtool translate /tmp/p --effort low
.build/debug/prtool align /tmp/p             # paragraph alignment for side-by-side mode (needs original.pdf and translated.pdf)
.build/debug/prtool radar vla --days 14      # research radar: collect and rank by rules (vla / llm / agentic; --posts shows only posts and new models, --prompt prints the AI curation prompt)
.build/debug/prtool organize <library dir>   # dry run of auto-organize: prints Codex's plan for unfiled papers, changes nothing (--prompt prints the prompt only)
scripts/demo/make_demo.sh                    # re-record and re-edit the demo GIFs in this README (see scripts/demo/README.md, in Chinese)
```

## License

[MIT](LICENSE). The bundled KaTeX (`Resources/web/vendor/katex`) is under its own MIT license.
