// Markdown + KaTeX 渲染（先保护公式，避免被 Markdown 解析破坏）
(function () {
  const esc = (s) => String(s).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
  window.escapeHtml = esc;

  function renderMath(tex, display, macros) {
    try {
      return katex.renderToString(tex, { displayMode: display, throwOnError: false, strict: "ignore", trust: false, macros: macros || {} });
    } catch (e) {
      return '<code>' + esc(tex) + '</code>';
    }
  }
  window.renderMath = renderMath;

  window.renderMarkdown = function (src, macros) {
    if (!src) return "";
    const codes = [];
    const maths = [];
    let text = String(src);
    // 1. 保护代码
    text = text.replace(/```[\s\S]*?(```|$)|`[^`\n]+`/g, (m) => { codes.push(m); return "\u0000C" + (codes.length - 1) + "\u0000"; });
    // 2. 保护公式
    text = text.replace(/\$\$([\s\S]+?)\$\$|\\\[([\s\S]+?)\\\]|\\\(([\s\S]+?)\\\)|\$(?![\s$])((?:\\\$|[^$\n])+?)(?<![\s\\])\$(?!\d)/g,
      (m, d1, d2, i1, i2) => {
        const display = d1 !== undefined || d2 !== undefined;
        const tex = d1 !== undefined ? d1 : d2 !== undefined ? d2 : i1 !== undefined ? i1 : i2;
        maths.push({ tex, display });
        return "@@MATH" + (maths.length - 1) + "@@";
      });
    // 3. 还原代码后交给 marked
    text = text.replace(/\u0000C(\d+)\u0000/g, (m, i) => codes[+i]);
    let html = marked.parse(text, { gfm: true, breaks: false });
    html = html.replace(/@@MATH(\d+)@@/g, (m, i) => {
      const it = maths[+i];
      return it ? renderMath(it.tex, it.display, macros) : m;
    });
    return html;
  };

  // 与原生通信
  window.bridge = function (msg) {
    try { window.webkit.messageHandlers.bridge.postMessage(msg); } catch (e) {}
  };
})();
