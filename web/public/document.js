export function el(tag, text, cls) {
  const n = document.createElement(tag);
  if (text != null) n.textContent = text;
  if (cls) n.className = cls;
  return n;
}
function inline(node, text) {
  const tokens =
    /(\x60[^\x60\n]+\x60|\*\*[^*\n]+\*\*|\*[^*\n]+\*|\[[^\]\n]+\]\(https?:\/\/[^\s)]+\))/g;
  let start = 0;
  for (const match of text.matchAll(tokens)) {
    node.append(text.slice(start, match.index));
    const token = match[0];
    if (token.startsWith("[")) {
      const split = token.indexOf("](");
      const link = el("a", token.slice(1, split));
      link.href = token.slice(split + 2, -1);
      link.rel = "noreferrer";
      link.target = "_blank";
      node.append(link);
    } else {
      const strong = token.startsWith("**"),
        tag = strong ? "strong" : token[0] === "`" ? "code" : "em",
        length = strong ? 2 : 1;
      node.append(el(tag, token.slice(length, -length)));
    }
    start = match.index + token.length;
  }
  node.append(text.slice(start));
  return node;
}
export function markdown(text = "") {
  const box = el("div", null, "doc");
  let block = [],
    blockParent = box,
    code = false;
  const lists = [];
  function flush() {
    if (block.length) {
      blockParent.append(
        code ? el("pre", block.join("\n")) : inline(el("p"), block.join("\n")),
      );
      block = [];
    }
  }
  for (const line of String(text).split(/\r?\n/)) {
    if (line.startsWith("```")) {
      flush();
      code = !code;
      lists.length = 0;
      blockParent = box;
      continue;
    }
    if (code) {
      block.push(line);
      continue;
    }
    if (!line.trim()) {
      flush();
      continue;
    }
    const item = /^( *)([-*+]|\d{1,9}[.)])( +)(.*)$/.exec(line);
    if (item) {
      flush();
      const [, spaces, marker, padding, body] = item;
      const indent = spaces.length;
      const ordered = /^\d/.test(marker);
      const delimiter = marker.at(-1);
      while (lists.length) {
        const last = lists.at(-1);
        if (indent === last.indent && delimiter === last.delimiter) break;
        // Indentation past the parent's marker and padding starts a child.
        if (indent >= last.contentIndent) break;
        lists.pop();
      }
      let list = lists.at(-1);
      if (!list || list.indent !== indent) {
        const node = el(ordered ? "ol" : "ul");
        if (ordered) node.start = Number.parseInt(marker, 10);
        (list?.item ?? box).append(node);
        list = { node, indent, delimiter };
        lists.push(list);
      }
      list.contentIndent = indent + marker.length + padding.length;
      list.item = inline(el("li"), body);
      list.node.append(list.item);
      continue;
    }
    while (lists.length && line.search(/\S/) < lists.at(-1).contentIndent)
      lists.pop();
    const list = lists.at(-1);
    const parent = list?.item ?? box;
    if (parent !== blockParent) flush();
    blockParent = parent;
    const h = /^(#{1,6}) (.*)/.exec(line);
    if (h) {
      flush();
      box.append(inline(el("h" + Math.min(3, h[1].length + 1)), h[2]));
    } else block.push(list ? line.slice(list.contentIndent) : line);
  }
  flush();
  return box;
}
// Trim shared ends; bound the LCS matrix for unusually large proposals.
export function diff(oldText, newText) {
  const a = oldText.split("\n"),
    b = newText.split("\n"),
    out = el("div", null, "diff");
  function row(sign, line) {
    out.append(
      el(
        "div",
        sign + " " + line,
        sign === "+" ? "add" : sign === "−" ? "del" : "",
      ),
    );
  }
  let i = 0,
    j = 0,
    m = a.length,
    n = b.length;
  while (i < m && j < n && a[i] === b[j]) {
    row(" ", a[i++]);
    j++;
  }
  while (m > i && n > j && a[m - 1] === b[n - 1]) {
    m--;
    n--;
  }
  if ((m - i) * (n - j) <= 200000) {
    const x = i,
      y = j,
      w = n - y + 1,
      d = new Uint32Array((m - x + 1) * w);
    for (let k = m - 1; k >= x; k--)
      for (let l = n - 1; l >= y; l--) {
        const t = (k - x) * w + l - y;
        d[t] = a[k] === b[l] ? 1 + d[t + w + 1] : Math.max(d[t + w], d[t + 1]);
      }
    while (i < m && j < n) {
      const t = (i - x) * w + j - y;
      if (a[i] === b[j]) {
        row(" ", a[i++]);
        j++;
      } else if (d[t + w] >= d[t + 1]) row("−", a[i++]);
      else row("+", b[j++]);
    }
  }
  while (i < m) row("−", a[i++]);
  while (j < n) row("+", b[j++]);
  while (i < a.length) row(" ", a[i++]);
  return out;
}
