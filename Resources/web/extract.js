// 从网页中提取文章正文（技术报告、博客等），返回 JSON 字符串。
// 在隐藏的 WKWebView 中执行：用浏览器自己的 DOM，HTML5 标签、JS 渲染的页面都能处理。
(function () {
  const clean = (s) => (s || "").replace(/­/g, "").replace(/[​‌‍﻿]/g, "").replace(/[↩↑]/g, "").replace(/\s+/g, " ").trim();
  const meta = (names) => {
    for (const n of names) {
      const el = document.querySelector('meta[name="' + n + '"],meta[property="' + n + '"]');
      if (el && el.content && el.content.trim()) return el.content.trim();
    }
    return "";
  };
  const metas = (n) => [...document.querySelectorAll('meta[name="' + n + '"]')].map((m) => (m.content || "").trim()).filter(Boolean);
  const abs = (u) => { try { return u ? new URL(u, document.baseURI).href : ""; } catch (e) { return ""; } };
  const isDate = (s) => /\b(19|20)\d{2}\b/.test(s) && !isNaN(Date.parse(s)) && s.length < 40;

  // 引用角标（<sup><a href="#ref-1">1</a></sup>）：改成“ [1]”，否则会和前面的词粘在一起（“Qwen3.51”）
  document.querySelectorAll("sup").forEach((s) => {
    const t = (s.textContent || "").trim();
    if (/^[\d,\s\u2013-]+$/.test(t) && t && (s.querySelector("a[href^='#']") || s.closest("a[href^='#']"))) {
      s.textContent = " [" + t.replace(/\s+/g, "") + "]";
    }
  });

  // 公式：KaTeX / MathJax v2 还原成 TeX
  document.querySelectorAll(".katex").forEach((k) => {
    const ann = k.querySelector('annotation[encoding="application/x-tex"]');
    if (!ann) return;
    const display = !!k.closest(".katex-display");
    (k.closest(".katex-display") || k).replaceWith(document.createTextNode(display ? " $$" + ann.textContent + "$$ " : "$" + ann.textContent + "$"));
  });
  document.querySelectorAll('script[type^="math/tex"]').forEach((s) => {
    const display = s.type.indexOf("display") >= 0;
    s.replaceWith(document.createTextNode(display ? " $$" + s.textContent + "$$ " : "$" + s.textContent + "$"));
  });

  const title = clean(meta(["citation_title", "og:title", "twitter:title"])) ||
    clean((document.querySelector("h1") || {}).textContent) || clean(document.title);
  const subtitleEl = document.querySelector("[class*='subtitle'],[class*='standfirst'],[class*='dek']");
  const subtitle = subtitleEl ? clean(subtitleEl.textContent) : "";

  // 作者
  let authors = metas("citation_author");
  if (!authors.length) {
    const a = meta(["author", "article:author", "parsely-author", "dc.creator"]);
    if (a && !/^https?:/.test(a)) authors = a.split(/\s*(?:,|;|\band\b)\s*/).map(clean).filter(Boolean);
  }
  const byline = document.querySelector("[class*='byline'],[class*='article-meta'],[class*='post-meta'],[itemprop='author']");
  let bylineDate = "";
  if (byline) {
    const pieces = [...byline.querySelectorAll(".team-name,[itemprop='name'],a[rel='author'],dd,[class*='author'] span,[class*='author'] a,time")]
      .map((e) => clean(e.textContent)).filter(Boolean);
    for (const t of pieces) {
      if (isDate(t)) { if (!bylineDate) bylineDate = t; continue; }
      if (!authors.length || authors.indexOf(t) < 0) {
        if (/^(authors?|published|date|by)$/i.test(t) || t.length > 80) continue;
        if (!authors.some((a) => t.indexOf(a) >= 0 || a.indexOf(t) >= 0)) authors.push(t);
      }
    }
  }
  authors = authors.map((a) => a.replace(/^by\s+/i, "")).filter((a) => a && a.length < 80).slice(0, 40);

  // 日期
  // 优先：元数据 → 署名区里的日期 → 页面上第一个 <time>（可能是别处的日期，放在最后）
  let date = meta(["citation_publication_date", "citation_date", "article:published_time", "date", "dc.date", "og:published_time"]);
  if (!date) date = bylineDate;
  if (!date) { const t = document.querySelector("time[datetime]"); if (t) date = t.getAttribute("datetime"); }
  const parsed = Date.parse(date);
  const dateISO = isNaN(parsed) ? "" : new Date(parsed).toISOString();

  // BibTeX
  let bibtex = "";
  for (const el of document.querySelectorAll("pre, code, textarea")) {
    const t = (el.textContent || "").trim();
    if (/^@\w+\s*\{/.test(t)) { bibtex = t; break; }
  }

  // 正文所在的元素：<p> 文字最多的容器
  // 署名区已单独读取，不再当作正文
  if (byline) byline.setAttribute("data-pr-skip", "1");
  const SKIP = "[data-pr-skip],script,style,noscript,nav,footer,aside,form,button,svg,canvas,template,details,dialog,select," +
    "[aria-hidden='true'],[hidden],.visually-hidden,.sr-only,.screen-reader-text,[class*='backlink'],[class*='share']," +
    "[class*='cookie'],[role='navigation'],[class*='newsletter'],[class*='comments'],[class*='subscribe'],[class*='related-posts']";
  const pText = (el) => { let n = 0; el.querySelectorAll("p").forEach((p) => { if (!p.closest(SKIP)) n += clean(p.textContent).length; }); return n; };
  let root = null;
  const cands = [...document.querySelectorAll("article,main,[role='main'],[class*='post-content'],[class*='entry-content'],[class*='article-body'],[class*='markdown-body'],#content")];
  let best = 0;
  for (const c of cands) best = Math.max(best, pText(c));
  if (best > 0) {
    // 选文字足够多的候选里最外层的那个（保留标题区、视频等），但不超出正文太多
    const good = cands.filter((c) => pText(c) >= best * 0.85);
    good.sort((a, b) => (a.contains(b) ? -1 : b.contains(a) ? 1 : 0));
    root = good[0];
  }
  if (!root) {
    const scores = new Map();
    document.querySelectorAll("p").forEach((p) => {
      const n = clean(p.textContent).length;
      if (n < 20) return;
      const a = p.parentElement, b = a && a.parentElement;
      if (a) scores.set(a, (scores.get(a) || 0) + n);
      if (b) scores.set(b, (scores.get(b) || 0) + n / 2);
    });
    let top = 0;
    scores.forEach((v, k) => { if (v > top) { top = v; root = k; } });
  }
  root = root || document.body;

  const blocks = [];
  let refLevel = 0;   // 处于“参考文献 / 引用”章节中时为该标题的级别
  const push = (b) => { if (refLevel) b.ref = true; blocks.push(b); };
  const text = (el) => clean(el.innerText !== undefined ? el.innerText : el.textContent);
  const imgSrc = (img) => {
    const lazy = img.getAttribute("data-src") || img.getAttribute("data-lazy-src") || img.getAttribute("data-original");
    if (lazy) return abs(lazy);
    if (img.currentSrc) return img.currentSrc;
    const srcset = img.getAttribute("srcset") || img.getAttribute("data-srcset");
    if (srcset) {
      const items = srcset.split(",").map((s) => s.trim().split(/\s+/)).filter((x) => x[0]);
      if (items.length) return abs(items[items.length - 1][0]);
    }
    return abs(img.getAttribute("src"));
  };
  const figureFrom = (el, caption) => {
    const imgs = [...el.querySelectorAll("img")].filter((i) => !i.closest(SKIP));
    const video = el.tagName === "VIDEO" ? el : el.querySelector("video");
    const iframe = el.tagName === "IFRAME" ? el : el.querySelector("iframe");
    if (imgs.length) {
      imgs.forEach((img, k) => push({ k: "fig", img: imgSrc(img), alt: clean(img.alt), caption: k === imgs.length - 1 ? caption : "" }));
      return;
    }
    if (video) {
      const src = abs(video.getAttribute("src") || (video.querySelector("source") || { getAttribute: () => "" }).getAttribute("src"));
      push({ k: "fig", img: abs(video.getAttribute("poster")), video: src, caption: caption || clean(video.getAttribute("aria-label")) });
      return;
    }
    if (iframe) {
      push({ k: "fig", link: abs(iframe.getAttribute("src")), caption: caption || clean(iframe.getAttribute("title")) });
      return;
    }
    if (caption) push({ k: "p", text: caption });
  };

  const BLOCKY = "p,h1,h2,h3,h4,h5,h6,li,blockquote,pre,figure,table,img,video,iframe,div,section,article,ul,ol,dl";
  function walk(el) {
    for (const node of el.childNodes) {
      if (node.nodeType !== 1) continue;
      if (node.matches(SKIP)) continue;
      const tag = node.tagName;
      if (/^H[1-6]$/.test(tag)) {
        const t = text(node);
        if (!t || t === title) continue;
        const level = +tag[1];
        if (refLevel && level <= refLevel) refLevel = 0;
        if (/^(references?|bibliography|citations?|cite this( work)?|how to cite|参考文献|引用)$/i.test(t)) { blocks.push({ k: "h", level, text: t }); refLevel = level; continue; }
        push({ k: "h", level, text: t });
        continue;
      }
      if (tag === "P") {
        if (node.querySelector("img")) figureFrom(node, "");
        const t = text(node);
        if (t && t !== subtitle) push({ k: "p", text: t });
        continue;
      }
      if (tag === "LI") {
        const copy = node.cloneNode(true);
        copy.querySelectorAll("ul,ol," + SKIP).forEach((x) => x.remove());
        const t = clean(copy.textContent);
        if (t) push({ k: "li", text: t });
        node.querySelectorAll(":scope > ul, :scope > ol").forEach(walk);
        continue;
      }
      if (tag === "BLOCKQUOTE") { const t = text(node); if (t) push({ k: "quote", text: t }); continue; }
      if (tag === "PRE") { const t = (node.textContent || "").replace(/\s+$/, ""); if (t) push({ k: "code", text: t }); continue; }
      if (tag === "TABLE") {
        const rows = [...node.querySelectorAll("tr")].map((tr) => [...tr.children].map((c) => clean(c.textContent)).join(" | ")).filter(Boolean);
        const cap = node.querySelector("caption");
        if (rows.length) push({ k: "table", text: rows.join("\n"), caption: cap ? clean(cap.textContent) : "" });
        continue;
      }
      if (tag === "FIGURE") {
        const cap = node.querySelector("figcaption");
        const table = node.querySelector("table");
        if (table && !node.querySelector("img,video,iframe")) {
          walk(node);
          continue;
        }
        figureFrom(node, cap ? text(cap) : "");
        continue;
      }
      if (tag === "IMG" || tag === "PICTURE" || tag === "VIDEO" || tag === "IFRAME") {
        if (tag === "IFRAME" && !/youtube|vimeo|bilibili|player|\.html/i.test(node.getAttribute("src") || "")) continue;
        figureFrom(node, "");
        continue;
      }
      if (tag === "FIGCAPTION") { const t = text(node); if (t) push({ k: "p", text: t }); continue; }
      if (tag === "DL") {
        node.querySelectorAll("dt,dd").forEach((d) => { const t = text(d); if (t) push({ k: d.tagName === "DT" ? "p" : "li", text: t }); });
        continue;
      }
      if (tag === "HR" || tag === "BR") continue;
      // 没有块级子元素的容器：当作一段文字
      if (!node.querySelector(BLOCKY)) {
        const t = text(node);
        if (t.length >= 40 && t !== subtitle && t !== title) push({ k: "p", text: t });
        continue;
      }
      walk(node);
    }
  }
  walk(root);

  // 去掉与标题、作者重复的块，以及完全相同的相邻块
  const out = [];
  for (const b of blocks) {
    const prev = out[out.length - 1];
    if (prev && prev.k === b.k && prev.text && prev.text === b.text) continue;
    if (b.k === "p" && authors.length && authors.indexOf(b.text) >= 0) continue;
    if (b.k === "p" && b.text && isDate(b.text) && b.text.length < 30) continue;
    out.push(b);
  }

  return JSON.stringify({
    url: location.href,
    title, subtitle, authors, date: dateISO,
    siteName: meta(["og:site_name", "application-name"]) || location.hostname.replace(/^www\./, ""),
    description: meta(["description", "og:description", "twitter:description"]),
    bibtex,
    pdfURL: abs(meta(["citation_pdf_url"])),
    arxivId: meta(["citation_arxiv_id"]),
    lang: document.documentElement.lang || "",
    blocks: out,
  });
})();
