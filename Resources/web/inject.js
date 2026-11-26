// 在原网页里每段下面插入译文（“网页翻译”模式）。
// 按文字内容匹配：只比较字母和数字，忽略空格、标点、引用角标的括号等差异。
(function () {
  if (window.__prApply) return;
  const style = document.createElement("style");
  style.textContent = [
    ".pr-zh { display: none; }",
    "html.pr-show-zh .pr-zh { display: block; }",
    ".pr-zh { font-family: 'PingFang SC', -apple-system, 'Helvetica Neue', sans-serif; margin: .35em 0 1em; padding-left: .75em;",
    "  border-left: 3px solid rgba(91,124,250,.55); opacity: .92; text-indent: 0; }",
    "h1.pr-zh, h2.pr-zh, h3.pr-zh, h4.pr-zh, h5.pr-zh, h6.pr-zh { border-left: none; padding-left: 0; margin-top: .15em; }",
    "li > .pr-zh, figcaption > .pr-zh, dd > .pr-zh, dt > .pr-zh { margin: .2em 0 .4em; }",
    // 仅中文：原文折叠成 0 高度而不是 display:none，里面的引用角标等仍有位置，网页的页边注释能对齐到中文段落
    "html.pr-zh-only .pr-orig-block { height: 0 !important; min-height: 0 !important; overflow: hidden !important; margin: 0 !important;",
    "  padding: 0 !important; border: 0 !important; opacity: 0 !important; }",
    "html.pr-zh-only .pr-orig { font-size: 0 !important; line-height: 0 !important; opacity: 0 !important; }",
    "html.pr-zh-only .pr-zh { border-left: none; padding-left: 0; opacity: 1; margin-top: 0; }",
  ].join("\n");
  (document.head || document.documentElement).appendChild(style);

  const norm = (s) => (s || "").normalize("NFKD").toLowerCase().replace(/[^\p{L}\p{N}]+/gu, "");
  const INSIDE = new Set(["LI", "FIGCAPTION", "DD", "DT", "SUMMARY"]);
  const LEAF_CONTAINER = "p,h1,h2,h3,h4,h5,h6,li,blockquote,pre,figure,table,div,section,article,ul,ol,dl";

  function clear() {
    document.querySelectorAll(".pr-zh").forEach((e) => e.remove());
    document.querySelectorAll(".pr-orig").forEach((span) => {
      while (span.firstChild) span.parentNode.insertBefore(span.firstChild, span);
      span.remove();
    });
    document.querySelectorAll(".pr-orig-block").forEach((e) => e.classList.remove("pr-orig-block"));
    document.querySelectorAll("[data-pr-done]").forEach((e) => e.removeAttribute("data-pr-done"));
  }

  function textOf(el) {
    if (el.tagName === "LI") {
      const c = el.cloneNode(true);
      c.querySelectorAll("ul,ol").forEach((x) => x.remove());
      return c.textContent;
    }
    return el.textContent;
  }

  /// pairs: [[原文, 译文], ...]；返回插入的段数
  window.__prApply = function (pairs) {
    clear();
    const map = new Map();
    for (const [src, zh] of pairs) {
      const k = norm(src);
      if (k.length >= 2 && zh && !map.has(k)) map.set(k, zh);
    }
    if (!map.size) return 0;
    let n = 0;
    const cands = document.querySelectorAll("h1,h2,h3,h4,h5,h6,p,li,blockquote,figcaption,dd,dt,summary,div,section,td,th");
    for (const el of cands) {
      if (el.closest(".pr-zh, script, style, noscript, svg")) continue;
      if ((el.tagName === "DIV" || el.tagName === "SECTION" || el.tagName === "TD" || el.tagName === "TH") && el.querySelector(LEAF_CONTAINER)) continue;
      if (el.parentElement && el.parentElement.closest("[data-pr-done]")) continue;
      const zh = map.get(norm(textOf(el)));
      if (!zh) continue;
      el.setAttribute("data-pr-done", "1");
      if (INSIDE.has(el.tagName)) {
        // 列表项、图注等：译文放在元素内部（另起一行），嵌套的子列表留在原处
        const wrap = document.createElement("span");
        wrap.className = "pr-orig";
        const nested = [...el.childNodes].filter((x) => x.nodeType === 1 && (x.tagName === "UL" || x.tagName === "OL"));
        [...el.childNodes].forEach((x) => { if (nested.indexOf(x) < 0) wrap.appendChild(x); });
        el.insertBefore(wrap, el.firstChild);
        const d = document.createElement("div");
        d.className = "pr-zh";
        d.textContent = zh;
        wrap.insertAdjacentElement("afterend", d);
      } else {
        // 段落、标题、引用：译文作为紧跟其后的同类元素，沿用网页自己的样式
        el.classList.add("pr-orig-block");
        const heading = /^H[1-6]$/.test(el.tagName);
        const d = document.createElement(heading ? el.tagName : el.tagName === "BLOCKQUOTE" ? "blockquote" : el.tagName === "P" ? "p" : "div");
        d.className = "pr-zh " + [...el.classList].filter((c) => c !== "pr-orig-block").join(" ");
        d.textContent = zh;
        el.insertAdjacentElement("afterend", d);
      }
      n++;
    }
    if (n) setTimeout(() => window.dispatchEvent(new Event("resize")), 0);
    return n;
  };

  // 切换显示方式：保持视口顶部的那一段不动，并让网页重新排版它自己的浮动内容（例如页边的引用注释）
  window.__prSetMode = function (show, zhOnly) {
    const root = document.documentElement;
    const wantShow = !!show, wantOnly = !!(show && zhOnly);
    if (root.classList.contains("pr-show-zh") === wantShow && root.classList.contains("pr-zh-only") === wantOnly) return;
    let anchor = null, offset = 0;
    const hit = document.elementFromPoint(window.innerWidth / 2, 90);
    if (hit) {
      anchor = hit.closest(".pr-zh, .pr-orig-block, [data-pr-done], p, h1, h2, h3, h4, li, figure, blockquote, table");
      if (anchor) offset = anchor.getBoundingClientRect().top;
    }
    root.classList.toggle("pr-show-zh", wantShow);
    root.classList.toggle("pr-zh-only", wantOnly);
    if (anchor) {
      let target = anchor;
      if (!target.getClientRects().length) {
        // 这一段被隐藏了：换成对应的另一种语言
        const next = target.nextElementSibling, prev = target.previousElementSibling;
        if (target.classList.contains("pr-orig-block") && next && next.classList.contains("pr-zh")) target = next;
        else if (target.classList.contains("pr-zh") && prev && prev.classList.contains("pr-orig-block")) target = prev;
      }
      if (target.getClientRects().length) window.scrollBy(0, target.getBoundingClientRect().top - offset);
    }
    window.dispatchEvent(new Event("resize"));
  };

  window.__prScrollFraction = function () {
    const max = Math.max(1, document.documentElement.scrollHeight - window.innerHeight);
    return Math.min(1, Math.max(0, window.scrollY / max));
  };
  window.__prScrollTo = function (f) {
    const max = Math.max(1, document.documentElement.scrollHeight - window.innerHeight);
    window.scrollTo(0, f * max);
  };

  // DOM 已解析完：通知 app 立即插入译文（不必等图片、内嵌图表、视频全部加载完）
  try { window.webkit.messageHandlers.prReady.postMessage(1); } catch (e) {}
})();
