#!/bin/bash
# 重新生成 README 里的演示动图（docs/media/zh 与 docs/media/en）。说明见 scripts/demo/README.md
#   scripts/demo/make_demo.sh                 全部：构建演示版 → 预置论文 → 录制四个场景 → 合成
#   scripts/demo/make_demo.sh build           只构建演示版 App 和工具
#   scripts/demo/make_demo.sh record <场景>   只录一个场景（import / translate / compare / radar）
#   scripts/demo/make_demo.sh render [场景]   用已有录像重新合成（改了字幕、剪辑、光标位置之后）
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
DEMO="$ROOT/scripts/demo"
OUT="$ROOT/build/demo"                 # build/ 已在 .gitignore 里
APP="$OUT/app/Paper Reader.app"
BIN="$OUT/bin"
HOME_DIR="$OUT/home"                    # 演示版用的独立主目录（设置、文献库都在这里）
SCENES=(import translate compare radar)
DEMO_PAPER="arxiv-1706.03762"

# 和 build_app.sh 一样：只装了 Command Line Tools 时改用其中较旧的 SDK
CLT=/Library/Developer/CommandLineTools
if [ -z "${SDKROOT:-}" ] && [ "$(xcode-select -p 2>/dev/null)" = "$CLT" ] \
   && [ ! -e "$CLT/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" ]; then
  for sdk in $(ls -d "$CLT"/SDKs/MacOSX2[0-6]*.sdk 2>/dev/null | sort -V -r); do export SDKROOT="$sdk"; break; done
fi

build() {
  echo "▶︎ 构建演示版 App（DEMO 编译开关）…"
  swift build -c release --product PaperReader -Xswiftc -DDEMO --scratch-path .build/demo
  local bin; bin="$(swift build -c release --product PaperReader -Xswiftc -DDEMO --scratch-path .build/demo --show-bin-path)/PaperReader"
  rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
  cp "$bin" "$APP/Contents/MacOS/PaperReader"
  cp -R Resources/web "$APP/Contents/Resources/web"
  cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
  # 独立的 Bundle ID，不影响平常用的 Paper Reader；固定浅色外观
  cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Paper Reader</string>
  <key>CFBundleIdentifier</key><string>app.paperreader.demo</string>
  <key>CFBundleExecutable</key><string>PaperReader</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>demo</string>
  <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSRequiresAquaSystemAppearance</key><true/>
</dict>
</plist>
PLIST
  codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
  echo "▶︎ 编译录制与合成工具…"
  mkdir -p "$BIN"
  swiftc -O "$DEMO/tools/recorder.swift" -o "$BIN/recorder"
  swiftc -O "$DEMO/tools/winid.swift" -o "$BIN/winid"
  swiftc -O "$DEMO/tools/gifframe.swift" -o "$BIN/gifframe"
  swiftc -O "$DEMO/tools/gifstat.swift" -o "$BIN/gifstat"
  swiftc -O "$DEMO/tools/compose/main.swift" "$DEMO/tools/compose/gif89.swift" -o "$BIN/compose"
}

reset_home() {
  rm -rf "$HOME_DIR"; mkdir -p "$HOME_DIR"
  # 演示版用你已登录的 Codex（不复制任何凭据，只是链接过去）
  [ -d "$HOME/.codex" ] && ln -s "$HOME/.codex" "$HOME_DIR/.codex"
}

# 运行一个场景：启动演示版 → 等窗口就绪 → （可选）开始录制 → 发出开始信号 → 等脚本结束
run_scene() {
  local scene=$1 record=${2:-}
  local dir="$OUT/scenes/$scene"
  mkdir -p "$dir"; rm -f "$dir"/{ready,go,done,events.jsonl,app.log,recorder.log} "$dir"/rec.mp4*
  pkill -f "$APP/Contents/MacOS/PaperReader" 2>/dev/null || true; sleep 1
  PR_DEMO=$scene PR_DEMO_DIR="$dir" CFFIXED_USER_HOME="$HOME_DIR" "$APP/Contents/MacOS/PaperReader" > "$dir/app.log" 2>&1 &
  local apid=$!
  for _ in $(seq 1 120); do [ -f "$dir/ready" ] && break; sleep 0.5; done
  [ -f "$dir/ready" ] || { echo "演示版没有就绪，见 $dir/app.log"; kill $apid; exit 1; }
  local wid; wid=$("$BIN/winid" $apid | cut -d' ' -f1)
  local rpid=""
  if [ "$record" = "record" ]; then
    "$BIN/recorder" "$wid" "$dir/rec.mp4" > "$dir/recorder.log" 2>&1 &
    rpid=$!
    for _ in $(seq 1 40); do [ -s "$dir/rec.mp4" ] && break; sleep 0.25; done
    [ -s "$dir/rec.mp4" ] || { echo "录制没有开始（是否已给终端「屏幕录制」权限？），见 $dir/recorder.log"; kill $apid $rpid; exit 1; }
    sleep 0.5
  fi
  echo "▶︎ 场景 $scene${record:+（录制中）}…"
  touch "$dir/go"
  while [ ! -f "$dir/done" ]; do kill -0 $apid 2>/dev/null || { echo "演示版意外退出，见 $dir/app.log"; exit 1; }; sleep 1; done
  if [ -n "$rpid" ]; then sleep 0.5; touch "$dir/rec.mp4.stop"; wait $rpid; fi
  kill $apid 2>/dev/null || true; sleep 1
}

# 导入场景结束时自动翻译会被打断：清掉译文，让翻译场景从「开始翻译」开始
reset_translation() {
  local p="$HOME_DIR/PaperReader Library/papers/$DEMO_PAPER"
  [ -d "$p" ] || return 0
  rm -rf "$p"/{translated.pdf,segments.json,bilingual.json,glossary.json,build_zh,logs}
  python3 - "$p/paper.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d["translation"] = {"status": "none", "progress": 0, "hasPDF": False, "hasBilingual": False}
d.pop("titleZh", None); d.pop("abstractZh", None)
json.dump(d, open(p, "w"), ensure_ascii=False, indent=2)
PY
}

record() {
  local scene=$1
  [ "$scene" = "translate" ] && reset_translation
  run_scene "$scene" record
}

render() {
  mkdir -p docs/media/zh docs/media/en "$OUT/out"
  local list=("$@")
  [ ${#list[@]} -eq 0 ] && list=("${SCENES[@]}")
  for scene in "${list[@]}"; do
    echo "▶︎ 合成 $scene…"
    "$BIN/compose" render "$DEMO/scenes/$scene.json"
    "$BIN/compose" render "$DEMO/scenes/$scene.json" --map "$DEMO/scenes/captions.en.json" --out "docs/media/en/$scene.gif"
  done
}

case "${1:-all}" in
  build) build ;;
  record) [ -x "$BIN/recorder" ] || build; record "${2:?用法：$0 record <import|translate|compare|radar>}" ;;
  render) [ -x "$BIN/compose" ] || build; shift; render "$@" ;;
  all)
    build
    reset_home
    run_scene seed
    for s in "${SCENES[@]}"; do record "$s"; done
    render
    echo "✅ 完成：docs/media/zh、docs/media/en"
    ;;
  *) echo "用法：$0 [all | build | record <场景> | render [场景…]]"; exit 2 ;;
esac
