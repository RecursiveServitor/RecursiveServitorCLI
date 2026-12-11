import { el, markdown, diff } from "./document.js";
import { createExecutionInspector, executionRelations, executionTracks } from "./execution.js";
const $ = (id) => document.getElementById(id);
const canvas = $("canvas"),
  world = $("world"),
  panel = $("panel"),
  detail = $("detail"),
  composer = $("composer"),
  banner = $("notice"),
  pendingRetry = $("pending-retry"),
  canvasMenu = $("canvas-menu"),
  noticesMenu = $("notices");
const canvasTools = $("canvas-tools");
const showDependents = $("show-dependents");
const showDispatches = $("show-dispatches");
const reducedMotion = matchMedia("(prefers-reduced-motion: reduce)");
const minimumZoom = 0.02;
const defaultVisibility = { active: false, activity: false, pending: true, blocked: true, completed: true, cancelled: true, history: false };
let graph = { nodes: [], edges: [] },
  project = "",
  positions = {},
  view,
  layoutMotion = null,
  automaticLayout = true,
  layoutPending = false,
  renderedTopology = "",
  notices = [],
  selected = "",
  current = null,
  detailToken = 0,
  detailSig = "",
  selectionStamp = "",
  busy = false,
  visibility = { ...defaultVisibility },
  composeTarget = null,
  composerTriggers = [],
  composerChoice = null,
  composerCatalogError = "",
  briefAnchor = null;
let controllerStatus = null;
let changingDispatch = false;
let index = new Map(),
  specHeads = new Map(),
  shown = new Set(),
  canvasEdges = [],
  statuses = new Map(),
  drag = null,
  pointers = new Map(),
  pinch = null,
  muteClick = false;
const enc = encodeURIComponent;
const kindName = {
  work: "Task",
  activity: "Controller",
  execution: "Execution",
  brief: "Brief",
  draft: "Proposal",
  spec: "Specification",
  interview: "Interview",
  workflow: "Workflow",
  publication: "Publication",
  subscription: "Subscription",
  evidence: "Evidence",
  run: "Executor",
};
const readable = (s) => String(s ?? "").replaceAll("_", " ");
const key = (k) => "telos:" + project + ":" + k;
const execution = createExecutionInspector($("execution"), request);
let decisionListOpen = false;
let decisionListStamp = "";
let graphStamp = "";

// CLI subprocesses can serialize the same record with different key order.
function signature(value) {
  return JSON.stringify(value, (_, item) => {
    if (!item || typeof item !== "object" || Array.isArray(item)) return item;
    return Object.fromEntries(Object.keys(item).sort().map((k) => [k, item[k]]));
  });
}
function read(store, k, fallback) {
  try {
    return JSON.parse(store.getItem(key(k))) ?? fallback;
  } catch {
    return fallback;
  }
}
function save(store, k, v) {
  try {
    if (v === null) store.removeItem(key(k));
    else store.setItem(key(k), JSON.stringify(v));
  } catch {
    notice("Browser storage is full or unavailable. Keep this tab open.");
  }
}
let noticeTimer, fadeTimer;
function renderNotices() {
  if (noticesMenu.open) $("notice-history").replaceChildren(...notices.map(({ message, at }) => {
    const item = el("li");
    const date = new Date(at);
    const time = el("time", date.toLocaleString([], { month: "short", day: "numeric", hour: "2-digit", minute: "2-digit" }));
    time.dateTime = at;
    item.append(time, document.createTextNode(message));
    return item;
  }));
  $("retry-count").hidden = pendingRetry.hidden;
  const summary = noticesMenu.querySelector("summary");
  if (pendingRetry.hidden) summary.removeAttribute("aria-describedby");
  else summary.setAttribute("aria-describedby", "retry-status");
  noticesMenu.hidden = !notices.length && pendingRetry.hidden;
}
function saveNotices() {
  try {
    localStorage.setItem(key("notices"), JSON.stringify(notices));
  } catch { /* The in-memory history still works. */ }
}
function notice(msg) {
  const text = $("notice-text");
  if (msg && msg === text.textContent && !banner.hidden && !banner.hasAttribute("data-fading")) return;
  clearTimeout(noticeTimer);
  clearTimeout(fadeTimer);
  text.textContent = msg;
  banner.toggleAttribute("data-fading", false);
  banner.hidden = !msg;
  if (!msg) return;
  notices.unshift({ message: msg, at: new Date().toISOString() });
  if (project) saveNotices();
  renderNotices();
  noticeTimer = setTimeout(() => {
    banner.setAttribute("data-fading", "");
    fadeTimer = setTimeout(() => { banner.hidden = true; }, 220);
  }, 4500);
}
async function request(path, data) {
  const res = await fetch(
    "/api/" + path,
    data
      ? {
          method: "POST",
          headers: {
            "Content-Type": "application/json",
            "X-Servitor-Project": project,
          },
          body: JSON.stringify(data),
        }
      : {},
  );
  const result = await res.json();
  if (!res.ok)
    throw Object.assign(new Error(result.message), { status: res.status });
  return result;
}
function btn(label, fn, cls) {
  const b = el("button", label, cls);
  b.type = "button";
  b.onclick = fn;
  return b;
}
function fold(title, content) {
  const d = el("details");
  d.append(el("summary", title), content);
  return d;
}
function specRevisions(n) {
  return n.id ? graph.nodes.filter((v) => v.kind === "spec" && v.id === n.id)
    .sort((a, b) => b.revision - a.revision) : [n];
}
function pinnedSpec(n) {
  const ref = n.base_ref ?? (n.kind === "work" ? n.spec_ref : null) ?? (n.kind === "workflow"
    ? n.spec_ref ?? graph.edges.find((edge) => edge.to === n.key && edge.relation === "spec")?.from : null);
  const pinned = index.get(ref);
  return pinned?.kind === "spec" ? pinned : null;
}
function olderSpec(n) {
  const pinned = pinnedSpec(n);
  return pinned?.state === "superseded" ? pinned : null;
}
function specRevisionPath(n) {
  return "specs/" + enc(n.id) + "/revisions/" + n.revision;
}
function proposalDisposition(n) {
  if (n.state === "published") {
    const revision = index.get(n.spec_ref)?.revision;
    return revision ? "Published as r" + revision : "Published";
  }
  return ({
    awaiting_review: "Awaiting review",
    changes_requested: "Changes requested",
    superseded: "Superseded",
    approved: "Approved · awaiting publication",
    outcome_unknown: "Outcome unknown",
  })[n.state] ?? readable(n.state);
}
function positionKey(key) {
  const node = index.get(key);
  return node?.kind === "spec" && node.id && node.state === "published" ? "spec-head:" + node.id : key;
}
function loc(key) {
  return positions[positionKey(key)] ?? { x: 0, y: 0 };
}
function displayPosition(key) {
  return layoutMotion?.positions.get(key) ?? loc(key);
}
function camera() {
  const visual = layoutMotion?.view ?? view;
  world.style.transform =
    "translate(" + visual.x + "px," + visual.y + "px) scale(" + visual.z + ")";
  world.classList.toggle("overview", view.z < 0.6);
  $("zoom").value = Math.round(visual.z * 100) + "%";
}
function stopLayoutMotion(keepCurrent = false) {
  if (!layoutMotion) return;
  cancelAnimationFrame(layoutMotion.frame);
  if (keepCurrent) {
    for (const [key, point] of layoutMotion.positions) positions[positionKey(key)] = point;
    view = layoutMotion.view;
    remember();
  }
  layoutMotion = null;
}
function drawGeometry() {
  for (const button of $("nodes").children) {
    const { x, y } = displayPosition(button.dataset.key);
    button.style.left = x + "px";
    button.style.top = y + "px";
  }
  for (const retry of $("node-retries").children) {
    const { x, y } = displayPosition(retry.dataset.node);
    retry.style.left = x + retry.nodeWidth - 8 + "px";
    retry.style.top = y + "px";
  }
  camera();
  drawEdges();
}
function moveLayout(from, startView) {
  stopLayoutMotion();
  const tweens = new Map([...from].filter(([key, point]) =>
    shown.has(key) && (loc(key).x !== point.x || loc(key).y !== point.y)));
  const endView = view;
  if (reducedMotion.matches || (!tweens.size &&
    startView.x === endView.x && startView.y === endView.y && startView.z === endView.z)) return;
  const motion = layoutMotion = { positions: tweens, view: startView, frame: 0 };
  const start = performance.now();
  function animate(now) {
    if (reducedMotion.matches || now >= start + 260) {
      layoutMotion = null;
    } else {
      const t = 1 - (1 - Math.max(0, now - start) / 260) ** 3;
      const lerp = (a, b) => a + (b - a) * t;
      for (const [key] of tweens) {
        const a = from.get(key), b = loc(key);
        tweens.set(key, { x: lerp(a.x, b.x), y: lerp(a.y, b.y) });
      }
      motion.view = { x: lerp(startView.x, endView.x), y: lerp(startView.y, endView.y), z: lerp(startView.z, endView.z) };
      motion.frame = requestAnimationFrame(animate);
    }
    drawGeometry();
  }
  motion.frame = requestAnimationFrame(animate);
}
function remember() {
  save(localStorage, "layout", { positions, view });
}
function focusNode(k) {
  stopLayoutMotion(true);
  drawGeometry();
  const p = loc(k);
  const top = canvas.getBoundingClientRect().top;
  const width = panel.hidden || innerWidth <= 700
    ? canvas.clientWidth
    : panel.getBoundingClientRect().left;
  view.x = width / 2 - (p.x + 104) * view.z;
  const height = panel.hidden || innerWidth > 700
    ? composer.getBoundingClientRect().top - top
    : canvas.clientHeight * 0.36;
  view.y = height / 2 - (p.y + 42) * view.z;
  camera();
  remember();
}
function zoom(f, x = canvas.clientWidth / 2, y = canvas.clientHeight / 2) {
  stopLayoutMotion(true);
  const z = Math.max(minimumZoom, Math.min(2, view.z * f)),
    r = z / view.z;
  view = { x: x - (x - view.x) * r, y: y - (y - view.y) * r, z };
  camera();
  remember();
}
function fit() {
  let keys = new Set(shown);
  if (selected && shown.has(selected)) {
    keys = new Set([selected]);
    for (const k of keys)
      for (const e of canvasEdges) {
        if (e.from === k && shown.has(e.to)) keys.add(e.to);
        if (e.to === k && shown.has(e.from)) keys.add(e.from);
      }
  }
  stopLayoutMotion();
  view = fittedView(keys);
  drawGeometry();
  remember();
}
function fittedView(keys) {
  if (!keys.size) return view;
  const pts = [...keys].map(loc);
  const xs = pts.map((p) => p.x),
    ys = pts.map((p) => p.y);
  const x = Math.min(...xs),
    y = Math.min(...ys),
    w = Math.max(...xs) + 208 - x,
    h = Math.max(...ys) + 90 - y;
  const cw =
      canvas.clientWidth -
      (panel.hidden || innerWidth <= 700 ? 0 : panel.offsetWidth + 14),
    overlayTop = !panel.hidden && innerWidth <= 700
      ? panel.getBoundingClientRect().top
      : composer.getBoundingClientRect().top,
    ch = overlayTop - canvas.getBoundingClientRect().top;
  const z = Math.max(minimumZoom, Math.min(1.25, (cw - 52) / w, (ch - 60) / h));
  return { x: (cw - w * z) / 2 - x * z, y: (ch - h * z) / 2 - y * z, z };
}
function autoLayout() {
  const keys = [...shown].sort();
  const links = new Map(keys.map((key) => [key, { incoming: [], outgoing: [] }]));
  for (const { from, to, relation } of canvasEdges) {
    // Acceptance cites evidence from the Work that produced it.
    if (!links.has(from) || !links.has(to) || from === to || relation === "supports acceptance") continue;
    links.get(from).outgoing.push(to);
    links.get(to).incoming.push(from);
  }
  const remaining = new Set(keys);
  const remainingInputs = new Map(keys.map((key) => [key, links.get(key).incoming.length]));
  const ready = keys.filter((key) => !remainingInputs.get(key));
  const ranks = new Map(keys.map((key) => [key, 0]));
  const columns = [];
  let head = 0;
  while (remaining.size) {
    // A cross-reference can form a cycle in the projection. Keep prerequisite edges forward.
    const key = head < ready.length ? ready[head++] : [...remaining].find((key) =>
      !canvasEdges.some((e) => isPrerequisite(e, key) && remaining.has(e.from))
    ) ?? remaining.values().next().value;
    if (!remaining.delete(key)) continue;
    const rank = ranks.get(key);
    (columns[rank] ??= []).push(key);
    for (const next of links.get(key).outgoing) {
      if (!remaining.has(next)) continue;
      ranks.set(next, Math.max(ranks.get(next), rank + 1));
      const count = remainingInputs.get(next) - 1;
      remainingInputs.set(next, count);
      if (count === 0) ready.push(next);
    }
  }

  const centers = new Map();
  // Fit can switch text sizes. Reserve enough space at either zoom level.
  const overview = world.classList.contains("overview");
  const buttons = Array.from($("nodes").children);
  world.classList.remove("overview");
  const heights = new Map(buttons.map((button) => [button.dataset.key, Math.max(100, button.offsetHeight)]));
  world.classList.add("overview");
  for (const button of buttons) {
    const key = button.dataset.key;
    heights.set(key, Math.max(heights.get(key), button.offsetHeight));
  }
  world.classList.toggle("overview", overview);
  for (const [column, nodes] of columns.entries()) {
    const order = new Map();
    for (const [row, key] of nodes.entries()) {
      const inputs = links.get(key).incoming.filter((from) => centers.has(from));
      order.set(key, inputs.length
        ? inputs.reduce((sum, from) => sum + centers.get(from), 0) / inputs.length
        : row * 136);
    }
    nodes.sort((a, b) => order.get(a) - order.get(b) || a.localeCompare(b));
    let y = 0;
    for (const key of nodes) {
      positions[positionKey(key)] = { x: column * 292, y };
      const height = heights.get(key) ?? 100;
      centers.set(key, y + height / 2);
      y += height + 36;
    }
  }
}
function place() {
  for (const key of shown) {
    const node = index.get(key);
    const anchor = positionKey(key);
    if (positions[anchor]) continue;
    const formerHead = node.kind === "spec" && anchor !== key
      ? specRevisions(node).find((revision) => positions[revision.key]) : null;
    const saved = positions[key] ?? positions[formerHead?.key] ??
      (node.change ? positions["brief:" + node.id] : null);
    if (saved) positions[anchor] = { ...saved };
  }
  const todo = new Set([...shown].filter((k) => !Object.hasOwn(positions, positionKey(k))));
  while (todo.size) {
    const k =
      [...todo].find((k) =>
        graph.edges.some((e) => e.to === k && positions[positionKey(e.from)]),
      ) ??
      [...todo].find(
        (k) => !graph.edges.some((e) => e.to === k && todo.has(e.from)),
      ) ??
      todo.values().next().value;
    const parent = graph.edges.find((e) => e.to === k && positions[positionKey(e.from)]);
    let x = parent ? loc(parent.from).x + 264 : 0,
      y = parent ? loc(parent.from).y : 0,
      offset = 0;
    while (
      Object.values(positions).some(
        (p) => Math.abs(p.x - x) < 224 && Math.abs(p.y - y) < 108,
      )
    ) {
      offset++;
      y =
        (parent ? loc(parent.from).y : 0) +
        Math.ceil(offset / 2) * (offset % 2 ? 124 : -124);
    }
    positions[positionKey(k)] = { x, y };
    todo.delete(k);
  }
}
const portSides = ["left", "right", "top", "bottom"];
function isPrerequisite(edge, node) {
  return edge.relation === "prerequisite" && edge.to === node;
}
function edgeEmphasis(edge, node) {
  if (!node || (edge.from !== node && edge.to !== node)) return "";
  if (edge.relation !== "prerequisite") return "context";
  return isPrerequisite(edge, node) ? "prerequisite" : "dependent";
}
function projectPrerequisites(edges, outgoing) {
  const recorded = new Map();
  for (const { from, to, relation } of graph.edges) {
    if (relation !== "prerequisite") continue;
    if (!recorded.has(from)) recorded.set(from, []);
    recorded.get(from).push(to);
  }
  for (const from of shown) {
    const seen = new Set([from]);
    const pending = (recorded.get(from) ?? []).filter((to) => !shown.has(to));
    while (pending.length) {
      const to = pending.pop();
      if (seen.has(to) || !index.has(to) || index.get(to).archived) continue;
      seen.add(to);
      if (!shown.has(to)) {
        for (const next of recorded.get(to) ?? []) pending.push(next);
        continue;
      }
      if (!outgoing.has(from)) outgoing.set(from, new Set());
      const neighbors = outgoing.get(from);
      if (neighbors.has(to)) continue;
      neighbors.add(to);
      edges.push({ from, to, relation: "prerequisite", projected: true });
    }
  }
}
function projectPublications(edges) {
  const publications = new Map();
  for (const { from, to, relation } of graph.edges) {
    if (relation !== "published" || shown.has(from) || index.get(from)?.kind !== "interview" ||
        index.get(from).archived || !shown.has(to) || index.get(to)?.kind !== "spec") continue;
    if (!publications.has(from)) publications.set(from, []);
    publications.get(from).push(to);
  }
  for (const { from, to: interview, relation } of graph.edges) {
    if (relation !== "opened" || !shown.has(from) || index.get(from)?.kind !== "brief") continue;
    for (const to of publications.get(interview) ?? []) {
      if (!edges.some((edge) => edge.from === from && edge.to === to && edge.relation === "published"))
        edges.push({ from, to, relation: "published", projected: true });
    }
  }
}
function visibleCanvasEdges() {
  const edges = graph.edges.filter(({ from, to }) => shown.has(from) && shown.has(to));
  const outgoing = new Map();
  for (const { from, to, relation } of edges) {
    if (relation !== "prerequisite") continue;
    if (!outgoing.has(from)) outgoing.set(from, new Set());
    outgoing.get(from).add(to);
  }
  projectPrerequisites(edges, outgoing);
  projectPublications(edges);
  for (const edge of graph.edges) {
    if (!["revises", "derived work", "spec"].includes(edge.relation) ||
        shown.has(edge.from) || !shown.has(edge.to)) continue;
    const original = index.get(edge.from);
    const head = original?.kind === "spec" && specHeads.get(original.id);
    if (head && head !== edge.to && shown.has(head) &&
        !edges.some((e) => e.from === head && e.to === edge.to && e.relation === edge.relation))
      edges.push({ ...edge, from: head, projected: true });
  }
  return edges.filter(({ from, to, relation }) => {
    if (relation !== "prerequisite" || from === to) return true;
    const children = outgoing.get(from);
    if (children.size < 2) return true;

    // Test against the remaining edges so each removal preserves reachability.
    children.delete(to);
    const visited = new Set([from]);
    const pending = [...children];
    while (pending.length) {
      const key = pending.pop();
      if (key === to) return false;
      if (visited.has(key)) continue;
      visited.add(key);
      for (const next of outgoing.get(key) ?? []) pending.push(next);
    }
    children.add(to);
    return true;
  });
}
function drawEdges() {
  const svg = $("edges"),
    ns = "http://www.w3.org/2000/svg";
  const bounds = new Map(
    Array.from($("nodes").children, (button) => {
      const key = button.dataset.key;
      const { x, y } = displayPosition(key);
      const halfWidth = button.offsetWidth / 2,
        halfHeight = button.offsetHeight / 2;
      return [
        key,
        {
          button, halfWidth, halfHeight,
          x: x + halfWidth, y: y + halfHeight,
          ports: new Set(),
        },
      ];
    }),
  );
  const otherEdges = document.createDocumentFragment();
  const selectedEdges = document.createDocumentFragment();
  for (const e of canvasEdges) {
    const a = bounds.get(e.from),
      b = bounds.get(e.to);
    if (!a || !b) continue;
    const dx = b.x - a.x,
      dy = b.y - a.y;
    const horizontal =
      Math.abs(dx) / (a.halfWidth + b.halfWidth) >=
      Math.abs(dy) / (a.halfHeight + b.halfHeight);
    const dir = (horizontal ? dx : dy) >= 0 ? 1 : -1;
    const [forward, backward] = horizontal ? ["right", "left"] : ["bottom", "top"];
    a.ports.add(dir > 0 ? forward : backward);
    b.ports.add(dir > 0 ? backward : forward);

    const x = a.x + (horizontal ? dir * a.halfWidth : 0),
      y = a.y + (horizontal ? 0 : dir * a.halfHeight),
      u = b.x - (horizontal ? dir * b.halfWidth : 0),
      v = b.y - (horizontal ? 0 : dir * b.halfHeight);
    const curve = dir * Math.max(32, Math.abs(horizontal ? u - x : v - y) * 0.45),
      cx = horizontal ? curve : 0,
      cy = horizontal ? 0 : curve;
    const line = document.createElementNS(ns, "path");
    line.setAttribute(
      "d",
      `M ${x} ${y} C ${x + cx} ${y + cy}, ${u - cx} ${v - cy}, ${u} ${v}`,
    );
    const title = document.createElementNS(ns, "title");
    if (e.projected) line.dataset.projected = "";
    const relation = e.projected && e.relation === "published" ? "published as" : e.relation;
    title.textContent = relation + (e.projected ? " (via hidden nodes)" : "");
    line.append(title);
    const emphasis = edgeEmphasis(e, selected);
    if (emphasis) line.dataset.emphasis = emphasis;
    (emphasis ? selectedEdges : otherEdges).append(line);
  }
  svg.replaceChildren(otherEdges, selectedEdges);
  for (const { button, ports } of bounds.values())
    button.dataset.ports = [...ports].join(" ");
}
const nodeResize = new ResizeObserver(drawEdges);
const executionKinds = new Set(["activity", "run", "execution"]);
const pendingStates = new Set(["awaiting_inputs", "open", "pending", "queued", "waiting",
  "submitted", "prepared", "scheduled", "launch_requested", "starting", "linked", "claimed",
  "assessing", "planning", "admitting", "materializing", "executing", "defining_work",
  "implementing", "testing", "reviewing", "integrating", "publishing"]);
const activeRunStates = new Set(["provider", "job", "running"]);
const completedStates = new Set(["accepted", "applied", "done", "finished", "observed",
  "published", "recorded", "satisfied", "succeeded", "delivered"]);
function needsOperator(node) {
  return node.decision || (node.kind === "interview" &&
    ["awaiting_answer", "awaiting_review"].includes(node.state));
}
function executionActivity() {
  const running = new Set();
  const waiting = new Set();
  const traces = [];
  const delegated = new Set();
  const parents = new Map();
  for (const { from, to, relation } of graph.edges) {
    if (!["dispatch", "scheduled", "recorded", "execution"].includes(relation)) continue;
    if (!parents.has(to)) parents.set(to, []);
    parents.get(to).push(from);
    if (relation === "scheduled" || (relation === "recorded" && index.get(to)?.state === "running"))
      delegated.add(from);
  }
  for (const node of graph.nodes) {
    if (node.archived || delegated.has(node.key) || !executionKinds.has(node.kind)) continue;
    const active = node.kind === "run" ? activeRunStates.has(node.state)
      : node.state === "running" || node.state === "recovery_running" || node.state === "effect_applying";
    if (!active && !pendingStates.has(node.state)) continue;
    const details = new Set();
    const subjects = new Set();
    const visited = new Set();
    const queue = [node.key];
    for (const key of queue) {
      const subject = index.get(key);
      if (visited.has(key) || !subject || subject.archived) continue;
      visited.add(key);
      if (executionKinds.has(subject.kind)) {
        details.add(key);
        queue.push(...(parents.get(key) ?? []));
      } else {
        subjects.add(key);
      }
    }
    const workflows = [...subjects].filter((key) => ["workflow", "interview"].includes(index.get(key).kind));
    const owners = workflows.length ? workflows : [...subjects];
    const state = active ? running : waiting;
    for (const key of [...details, ...owners]) state.add(key);
    if (active) traces.push({ source: node.key, owners });
  }
  return { running, waiting, traces };
}
function nodeCategory(node, running, waiting) {
  const state = node.recovery_state ?? node.state;
  if (needsOperator(node)) return "decision";
  if (node.blocked_by || ["blocked", "failed", "rejected", "recovery_blocked", "preparation_blocked"].includes(state))
    return "blocked";
  if (running.has(node.key) || state === "recovery_running" || state === "recovery_checkpoint") return "running";
  if (node.kind === "spec" && state === "published") return "";
  if (node.kind === "draft" && node.terminal) return "completed";
  if (["cancelled", "stopped", "superseded"].includes(state)) return "cancelled";
  if (node.terminal || completedStates.has(state)) return "completed";
  if (waiting.has(node.key) || pendingStates.has(state) || state === "recovery_queued") return "pending";
  if (node.kind === "workflow" && node.terminal === false) return "pending";
  return "";
}
function passesHardFilters(node, running, waiting) {
  if (node.archived && (!visibility.history || !visibility.cancelled)) return false;
  if (node.historical && !visibility.history) return false;
  const category = nodeCategory(node, running, waiting);
  return !["blocked", "completed", "cancelled"].includes(category) || visibility[category];
}
function nodeVisible(node, running, waiting, hasPrerequisite) {
  if (node.key === selected && !node.archived) return true;
  if (!passesHardFilters(node, running, waiting)) return false;
  const category = nodeCategory(node, running, waiting);
  if (category === "decision") return true;
  if (!node.historical && !executionKinds.has(node.kind) && node.kind !== "evidence"
      && !hasPrerequisite.has(node.key)) return true;
  if (executionKinds.has(node.kind)) {
    if (running.has(node.key)) return visibility.active;
    if (!visibility.activity) return false;
  }
  return category === "running" || !category || visibility[category];
}
function reachableNodes(start, outgoing) {
  const visited = new Set(start);
  for (const key of visited)
    for (const next of outgoing.get(key) ?? []) visited.add(next);
  return visited;
}
function selectedDownstream() {
  if (!index.has(selected)) {
    showDependents.checked = false;
    showDependents.disabled = true;
    showDispatches.checked = false;
    showDispatches.disabled = true;
    return [];
  }

  const prerequisites = new Map(), dispatches = new Map();
  for (const { from, to, relation } of graph.edges) {
    const target = index.get(to);
    if (!target || target.archived) continue;
    const outgoing = relation === "prerequisite" ? prerequisites
      : executionRelations.includes(relation) && executionKinds.has(target.kind) ? dispatches : null;
    if (!outgoing) continue;
    if (!outgoing.has(from)) outgoing.set(from, []);
    outgoing.get(from).push(to);
  }

  const dependents = reachableNodes([selected], prerequisites);
  showDependents.disabled = dependents.size === 1;
  showDispatches.disabled = ![...dependents].some((key) => dispatches.has(key));
  const subjects = showDependents.checked ? dependents : [selected];
  return showDispatches.checked ? reachableNodes(subjects, dispatches) : subjects;
}
function visibleNodes(running, waiting) {
  const hasPrerequisite = new Set(graph.edges.filter((edge) => edge.relation === "prerequisite").map((edge) => edge.to));
  const keys = new Set(graph.nodes.filter((node) => nodeVisible(node, running, waiting, hasPrerequisite)).map((node) => node.key));
  for (const key of selectedDownstream())
    if (key !== selected && passesHardFilters(index.get(key), running, waiting)) keys.add(key);
  const traces = new Map();
  for (const { from, to, relation } of graph.edges) {
    if (!keys.has(from) || !keys.has(to) || !executionKinds.has(index.get(to).kind)
        || !executionRelations.includes(relation)) continue;
    if (!traces.has(from)) traces.set(from, []);
    traces.get(from).push(to);
  }
  // Keep visible execution details attached to visible work, while preserving explicitly shown live runs.
  const roots = [...keys].filter((key) => !executionKinds.has(index.get(key).kind)
    || running.has(key) || key === selected);
  const connected = reachableNodes(roots, traces);
  for (const key of keys)
    if (!connected.has(key)) keys.delete(key);
  const linkedEvidence = new Set();
  for (const { from, to } of graph.edges) {
    if (!keys.has(from) || !keys.has(to)) continue;
    const sourceEvidence = index.get(from).kind === "evidence";
    const targetEvidence = index.get(to).kind === "evidence";
    if (sourceEvidence !== targetEvidence) linkedEvidence.add(sourceEvidence ? from : to);
  }
  for (const key of keys)
    if (index.get(key).kind === "evidence" && !linkedEvidence.has(key)) keys.delete(key);
  return keys;
}
function updateProgress(running, waiting) {
  const tracks = new Set(graph.nodes.filter((n) =>
    !n.archived && ["interview", "workflow", "work"].includes(n.kind)).map((n) => n.key));
  for (const { from, to, relation } of graph.edges) {
    const parent = index.get(from), child = index.get(to);
    if (!parent || !child || parent.archived || child.archived) continue;
    if (["planned", "started"].includes(relation) && parent.kind === "workflow" && child.kind === "workflow")
      tracks.delete(from);
    if (relation === "work" && parent.kind === "work" && child.kind === "workflow") tracks.delete(from);
    if (relation === "implements through" && child.kind === "work") tracks.delete(to);
  }
  const counts = new Map();
  for (const key of tracks) {
    const node = index.get(key);
    const category = nodeCategory(node, running, waiting) || "pending";
    const phase = category === "pending" && ["queued", "prerequisites"].includes(node.wait?.kind)
      ? node.wait.kind : category;
    counts.set(phase, (counts.get(phase) ?? 0) + 1);
  }
  const progress = $("flow-progress");
  progress.replaceChildren();
  progress.hidden = !tracks.size;
  for (const [category, label] of [
    ["running", "Running"], ["queued", "Queued"], ["prerequisites", "Waiting for prerequisites"],
    ["pending", "Pending"],
    ["blocked", "Blocked"], ["completed", "Complete"], ["cancelled", "Cancelled"],
  ]) {
    const count = counts.get(category);
    if (count) progress.append(el("span", count + " " + label, "progress-" + category));
  }
}
function showDecisionList(open) {
  decisionListOpen = open;
  $("needs-you").setAttribute("aria-expanded", String(open));
  $("decision-activity").hidden = !open;
}
async function openDecision(n) {
  showDecisionList(false);
  const projectAtSelection = project;
  const composerAtSelection = composeTarget;
  await openNode(n.key, true);
  if (project !== projectAtSelection || selected !== n.key || composeTarget !== composerAtSelection || !current) return;
  if (n.decision) {
    const decision = current.operator_decision;
    const choices = decision?.request.choices;
    if (decision?.id === n.decision && choices?.length === 1 && choices[0].text !== "none") {
      attachDecision(n, decision, choices[0]);
      return;
    }
  } else if (current.actions?.includes("answer") && current.sequence === n.sequence) {
    attachResponse({ action: "answer", id: n.id, sequence: n.sequence, title: n.title });
    return;
  }
  if (document.activeElement === document.body || document.activeElement === $("needs-you"))
    $("subject-title").focus({ preventScroll: true });
}
function updateDecisionList() {
  const decisions = graph.nodes.filter((n) => !n.archived && needsOperator(n));
  const toggle = $("needs-you");
  toggle.hidden = !decisions.length;
  if (!decisions.length) showDecisionList(false);
  const label = "Needs you · " + decisions.length;
  if (toggle.textContent !== label) toggle.textContent = label;
  const stamp = signature(decisions.map((n) => [n.key, n.sequence, n.state, n.decision, n.title, n.decision_prompt]));
  if (stamp === decisionListStamp) return;
  decisionListStamp = stamp;
  const list = $("decision-activity");
  const focused = list.contains(document.activeElement) && document.activeElement.dataset.node;
  const rows = new Map([...list.children].map((row) => [row.dataset.node, row]));
  for (const n of decisions) {
    const title = n.brief_title || n.title;
    const action = n.decision_prompt || (n.decision ? "Respond to decision" :
      n.state === "awaiting_answer" ? "Answer interview" : "Review proposal");
    const row = rows.get(n.key) ?? btn(null);
    rows.delete(n.key);
    row.dataset.node = n.key;
    row.onclick = () => openDecision(n);
    if (row.children[0]?.textContent !== title || row.children[1]?.textContent !== action)
      row.replaceChildren(el("strong", title), el("span", action));
    if (!row.isConnected) list.append(row);
  }
  for (const row of rows.values()) row.remove();
  if (focused && rows.has(focused) && !toggle.hidden) toggle.focus();
}
const waitLabels = {
  queued: "Queued", prerequisites: "Waiting for prerequisites", waiting_to_start: "Waiting to start",
};
function nodeStatus(n, running) {
  if (n.archived && n.kind !== "draft") return "Archived";
  let status = waitLabels[n.wait?.kind] ?? readable(n.state);
  if (running.has(n.key))
    status = n.kind === "interview" ? "Interpreter running"
      : n.kind === "workflow" ? "Running · " + readable(n.state) : "Running";
  else if (n.kind === "interview" && n.state === "awaiting_answer")
    status = "Waiting for your answer";
  else if (n.change && n.state === "awaiting_review") status = "Awaiting review";
  else if (n.change && n.state === "publishing") status = "Publishing";
  if (n.kind === "draft") status = proposalDisposition(n);
  const recoveryState = n.recovery_state ?? n.state;
  if (["recovery_queued", "recovery_running", "recovery_checkpoint"].includes(recoveryState)) status = "Investigating outcome";
  else if (recoveryState === "recovery_blocked") status = "Outcome unknown";
  else if (recoveryState === "preparation_blocked") status = "Blocked preparing execution";
  else if (recoveryState === "failed") status = "Failed";
  if (n.blocked_by) {
    const extra = (n.wait?.blockers?.length ?? 1) - 1;
    status = "Blocked by " + n.blocked_by.title + (extra ? " +" + extra : "");
  }
  if (n.decision) status = "Waiting for you";
  return status;
}
function addRunningOutline(button) {
  const ns = "http://www.w3.org/2000/svg";
  const outline = document.createElementNS(ns, "svg");
  outline.classList.add("running-outline");
  outline.setAttribute("aria-hidden", "true");
  const path = document.createElementNS(ns, "rect");
  path.setAttribute("pathLength", "100");
  outline.append(path);
  button.append(outline);
}
function draw(arrange) {
  const previous = shown, previousHeads = specHeads;
  index = new Map(graph.nodes.map((n) => [n.key, n]));
  specHeads = new Map(graph.nodes.filter((n) => n.kind === "spec" && n.state === "published").map((n) => [n.id, n.key]));
  const activity = executionActivity();
  updateDecisionList();
  const { running, traces } = activity;
  shown = visibleNodes(running, activity.waiting);
  canvasEdges = visibleCanvasEdges();
  const topology = signature([
    [...shown].sort(),
    canvasEdges.map(({ from, to, relation }) => JSON.stringify([from, to, relation])).sort(),
  ]);
  const headAdvanced = [...specHeads].some(([id, head]) =>
    previousHeads.has(id) && previousHeads.get(id) !== head);
  if (headAdvanced) layoutPending = false;
  else if (arrange === "update" && automaticLayout && topology !== renderedTopology && !briefAnchor)
    layoutPending = true;
  renderedTopology = topology;
  const reflow = arrange === "always" || (layoutPending && !pointers.size);
  const from = reflow ? new Map([...previous].map((key) => [key, { ...displayPosition(key) }])) : null;
  const startView = layoutMotion?.view ?? view;
  const highlighted = new Set(traces.flatMap(({ source, owners }) =>
    shown.has(source) ? [source] : owners.filter((key) => shown.has(key))));
  updateProgress(running, activity.waiting);
  statuses = new Map(graph.nodes.map((n) => [n.key, nodeStatus(n, running)]));
  place();
  const container = $("nodes"),
    existing = new Map([...container.children].map((n) => [n.dataset.positionKey, n]));
  const retryLayer = $("node-retries");
  const existingRetries = new Map([...retryLayer.children].map((b) => [b.dataset.node, b]));
  const retryPlaced = new Set();
  for (const k of shown) {
    const n = index.get(k),
      p = loc(k);
    const identity = positionKey(k);
    let b = existing.get(identity);
    existing.delete(identity);
    if (!b) {
      b = el("button", null, "node");
      b.dataset.positionKey = identity;
      b.dataset.kind = n.kind;
      b.append(
        el("span", n.change ? "Change" : kindName[n.kind], "eyebrow"),
        el("strong"),
        el("small"),
      );
      for (const side of portSides) {
        const port = el("span", null, "port port-" + side);
        port.setAttribute("aria-hidden", "true");
        b.append(port);
      }
      b.onclick = () => {
        if (!muteClick) openNode(b.dataset.key);
      };
      container.append(b);
      nodeResize.observe(b);
    }
    if (b.dataset.key !== k) b.dataset.key = k;
    b.setAttribute("aria-current", String(k === selected));
    b.children[1].textContent = n.brief_title || n.title || kindName[n.kind];
    const active = highlighted.has(k);
    if (active && !b.lastElementChild.classList.contains("running-outline"))
      addRunningOutline(b);
    b.toggleAttribute("data-running", active);
    const status = statuses.get(k);
    b.toggleAttribute("data-decision", !!n.decision);
    const basedOn = olderSpec(n);
    const revision = n.kind === "spec" && n.revision ? "r" + n.revision + " · " : "";
    const head = basedOn && index.get(specHeads.get(basedOn.id));
    b.children[2].textContent = revision + status + (basedOn ? " · Based on r" + basedOn.revision : "") +
      (head ? " · Current r" + head.revision : "");
    if (k === briefAnchor?.key || (n.change && "brief:" + n.id === briefAnchor?.key)) {
      p.x = briefAnchor.x - b.offsetWidth / 2;
      p.y = briefAnchor.y - b.offsetHeight / 2;
      briefAnchor = null;
    }
    if (n.retry?.available && !retryPlaced.has(n.retry.action)) {
      let retry = existingRetries.get(k);
      existingRetries.delete(k);
      if (retry?.dataset.workflowRetry !== workflowRetryKey(n.retry)) {
        retry?.remove();
        retry = workflowRetryButton(n.retry);
        retry.dataset.node = k;
        retry.classList.add("node-retry");
        retryLayer.append(retry);
      }
      retry.setAttribute("aria-label", "Retry " + n.title);
      retry.nodeWidth = b.offsetWidth;
      retryPlaced.add(n.retry.action);
    }
  }
  for (const retry of existingRetries.values()) retry.remove();
  for (const b of existing.values()) {
    nodeResize.unobserve(b);
    b.remove();
  }
  $("tools").hidden = !graph.nodes.some((n) => !n.archived);
  canvasMenu.hidden = $("tools").hidden;
  composer.toggleAttribute("data-docked", graph.nodes.length > 0);
  composer.hidden = false;
  updateComposer();
  if (reflow) {
    layoutPending = false;
    autoLayout();
    view = fittedView(shown);
    moveLayout(from, startView);
    remember();
  }
  drawGeometry();
}
function closePanel() {
  selected = "";
  current = null;
  detailToken++;
  panel.hidden = true;
  execution.clear();
  history.replaceState(null, "", location.pathname);
  draw();
}
async function openNode(k, center = false) {
  if (!index.has(k)) return;
  if (location.hash !== "#" + enc(k)) noticesMenu.open = false;
  if (selected !== k) {
    showDependents.checked = false;
    showDispatches.checked = false;
  }
  selected = k;
  history.replaceState(null, "", "#" + enc(k));
  panel.hidden = false;
  detailSig = "";
  selectionStamp = "";
  current = null;
  $("subject-title").hidden = true;
  detail.replaceChildren(el("p", "Loading…", "meta"));
  draw();
  updateExecution();
  if (center && shown.has(k)) focusNode(k);
  await refreshDetail();
}
function updateExecution() {
  execution.show(selected, executionTracks(graph, index, selected), (k) => openNode(k, true));
}
function connectionItems(n) {
  return graph.edges
    .filter((e) => e.from === n.key || e.to === n.key)
    .flatMap((e) => {
      const k = e.from === n.key ? e.to : e.from;
      const other = index.get(k);
      if (!other) return [];
      const group = e.relation === "dispatch" ? "dispatch" : edgeEmphasis(e, n.key);
      return [{
        key: k,
        title: other.title,
        relation: e.relation,
        group,
        status: e.relation === "prerequisite" && (other.blocked_by ? "Blocked" : statuses.get(k)),
      }];
    });
}
function connections(items, openDrawers) {
  const box = el("section");
  for (const [group, label] of [
    ["prerequisite", "Prerequisites"],
    ["dependent", "Dependents"],
    ["context", "Context"],
    ["dispatch", "Dispatch history"],
  ]) {
    const related = items.filter((item) => item.group === group);
    if (!related.length) continue;
    const dependency = group === "prerequisite" || group === "dependent";
    const links = dependency ? el("ul", null, "dependency-list") : el("div", null, "neighbors");
    for (const item of related) {
      const button = btn(dependency ? null : group === "dispatch" ? item.title : item.relation + " · " + item.title,
        () => openNode(item.key, true));
      if (dependency) {
        const status = item.status?.replace(/^./, (c) => c.toUpperCase());
        button.append(el("span", item.title), el("span", status, "dependency-status"));
        const row = el("li");
        row.append(button);
        links.append(row);
      } else {
        links.append(button);
      }
    }
    const drawer = fold(dependency || group === "dispatch" ? label + " · " + related.length : label, links);
    drawer.dataset.connectionDrawer = group;
    drawer.open = openDrawers.get(group) ?? group === "prerequisite";
    box.append(drawer);
  }
  return box;
}
function isReply(target) {
  return target?.action === "answer" || target?.action === "request-changes";
}
function briefKey(target) {
  return target?.briefKey ?? target?.key ?? "";
}
function draftKey(target) {
  if (target?.action === "decision") return "decision:" + target.id;
  return isReply(target)
    ? "reply:" + target.id + ":" + target.sequence
    : "brief:" + briefKey(target);
}
function triggerKey(trigger) {
  return JSON.stringify([trigger.selection, trigger.trigger, trigger.revision]);
}
function selectedTrigger() {
  return composerTriggers.find((entry) => triggerKey(entry) === composerChoice);
}
function isComposerStart(target) {
  return !isReply(target) && target?.action !== "decision";
}
async function loadComposerCatalog(initialize = false) {
  const expectedProject = project;
  let catalog;
  try {
    catalog = await request("composer");
  } catch (error) {
    if (expectedProject !== project) return;
    composerCatalogError = error.message;
    composerTriggers = [];
    updateComposerRoute();
    updateComposer();
    return;
  }
  if (expectedProject !== project) return;
  composerCatalogError = "";
  composerTriggers = catalog.triggers;
  if (initialize) {
    const defaultTrigger = composerTriggers.find((entry) => entry.selection === catalog.default.selection &&
      entry.trigger === catalog.default.trigger);
    const preference = read(sessionStorage, "composer_choice", defaultTrigger && triggerKey(defaultTrigger));
    composerChoice = read(sessionStorage, "composer_draft_choice", preference);
  }
  const picker = $("composer-workflow");
  picker.replaceChildren();
  const placeholder = new Option("Choose workflow", "");
  placeholder.disabled = true;
  picker.add(placeholder);
  for (const entry of composerTriggers) {
    const duplicate = composerTriggers.some((other) => other !== entry && other.label === entry.label);
    const label = duplicate ? `${entry.label} · ${entry.selection} / ${entry.trigger}` : entry.label;
    picker.add(new Option(label, triggerKey(entry)));
  }
  updateComposerRoute();
  updateComposer();
}
function composerRouteProblem(target) {
  if (!isComposerStart(target)) return "";
  const trigger = selectedTrigger();
  if (!trigger) return composerCatalogError || "Choose a workflow for this draft.";
  if (target?.action === "revise" && !trigger.attachments.includes("spec"))
    return "Choose a workflow that accepts specifications, or detach the specification.";
  return "";
}
function saveDraftChoice() {
  if (isComposerStart(composeTarget))
    save(sessionStorage, "composer_draft_choice", $("brief").value ? composerChoice : null);
}
const defaultComposerPrompt = "What do you want to build?";
function updateComposerRoute() {
  const picker = $("composer-workflow");
  const problem = composerRouteProblem(composeTarget);
  picker.hidden = !isComposerStart(composeTarget) || !composerTriggers.length;
  picker.value = selectedTrigger() ? composerChoice : "";
  $("composer-route-status").textContent = problem;
  $("composer-route-status").hidden = !problem;
  if (isComposerStart(composeTarget) && composeTarget?.action !== "revise") {
    const prompt = selectedTrigger()?.prompt ?? defaultComposerPrompt;
    const field = $("brief");
    field.placeholder = prompt;
    field.setAttribute("aria-label", prompt);
  }
}
function moveComposer(target, detaching = false) {
  const field = $("brief");
  const key = draftKey(target);
  const saved = read(sessionStorage, key, "");
  const text = detaching ? field.value : field.value || saved;
  if (saved && saved !== text) {
    const recoveryKey = "saved:" + key;
    const drafts = read(sessionStorage, recoveryKey, []);
    if (!drafts.includes(saved)) save(sessionStorage, recoveryKey, [...drafts, saved]);
  }
  save(sessionStorage, key, text);
  setComposer(target, true, text);
  saveDraftChoice();
}
function updateComposer() {
  const target = composeTarget;
  const node = target && index.get("interview:" + target.id);
  const expected = target?.action === "answer" ? "awaiting_answer" : "awaiting_review";
  // The detail request can see a newer visit than the last graph poll.
  const replying = isReply(target) && (!node || node.archived ||
    node.sequence > target.sequence ||
    (node.sequence === target.sequence && node.state !== expected));
  const decision = target?.action === "decision";
  const decisionNode = decision && index.get(target.key);
  const stale = replying || (decision && (!decisionNode ||
    (decisionNode.sequence >= target.sequence && decisionNode.decision !== target.id)));
  if (replying && node && !$("brief").value) {
    setComposer(null);
    return;
  }
  $("composer-stale").hidden = !stale;
  const acknowledged = decision && acknowledgedDecisions.has(signature([project, target.id]));
  $("composer-send").disabled = !!stale || !!submitting || !!acknowledged || !!composerRouteProblem(target) ||
    (decision && (!target.choice || target.choice.text === "none" ||
      (target.choice.text === "required" && !$("brief").value.trim())));
}
function setComposer(target, focus = false, text) {
  composeTarget = target;
  save(sessionStorage, "compose_target", target);
  const action = target?.action;
  const labels = {
    answer: ["Answer", "Your answer…", "Submit answer"],
    "request-changes": ["Requested changes", "What should change?", "Send requested changes"],
    revise: ["Revision brief", "What do you want to change?", "Submit revision brief"],
    decision: [target?.prompt || target?.textLabel || "Your response…", null, target?.choice?.label || "Send response"],
  };
  const [label, placeholder, send] = labels[action] ??
    [defaultComposerPrompt, null, "Submit brief"];
  const submitButton = $("composer-send");
  submitButton.setAttribute("aria-label", send);
  submitButton.title = send;
  const attachment = $("composer-target");
  attachment.textContent = target?.title ?? "";
  attachment.hidden = !target || action === "new";
  if (action === "revise" || isReply(target)) {
    const revision = action === "revise" ? "r" + target.revision : "";
    const attachedKey = action === "revise" ? target.key
      : action === "answer" ? "interview:" + target.id
      : "draft:" + target.sequence + ":" + target.id;
    const subject = action === "revise" ? "specification"
      : action === "answer" ? "interview" : "proposal";
    const chip = el("div", null, "spec-attachment");
    const open = btn(null, () => openNode(attachedKey), "attachment-open");
    open.append(el("span", target.title, "attachment-title"));
    open.setAttribute("aria-label", "Open " + subject + " " + target.title +
      (revision ? " · " + revision : ""));
    open.setAttribute("aria-controls", "panel");
    const badge = revision || (action === "request-changes" ? "Proposal" : "");
    if (badge) open.append(el("span", badge, "attachment-revision"));
    chip.append(open);
    const detach = btn("×", () => moveComposer(null, true), "attachment-remove");
    detach.setAttribute("aria-label", "Detach " + subject);
    detach.title = "Detach " + subject;
    chip.append(detach);
    attachment.replaceChildren(chip);
  }
  if (action === "decision") {
    const chip = el("div", null, "spec-attachment");
    const open = btn(target.title, () => openNode(target.key), "attachment-open");
    open.setAttribute("aria-label", "Open decision on " + target.title);
    const detach = btn("×", () => moveComposer(null, true), "attachment-remove");
    detach.setAttribute("aria-label", "Detach decision");
    chip.append(open, detach);
    attachment.replaceChildren(chip);
  }
  const field = $("brief");
  field.hidden = action === "decision" && (!target.choice || target.choice.text === "none");
  field.setAttribute("aria-label", label);
  field.placeholder = placeholder ?? label;
  field.value = text ?? read(sessionStorage, draftKey(target), "");
  $("new").hidden = !target;
  $("restore-draft").hidden = !read(sessionStorage, "saved:" + draftKey(target), []).length;
  updateComposerRoute();
  updateComposer();
  if (focus && !field.hidden) field.focus({ preventScroll: true });
}
function reviseSpec(spec) {
  moveComposer({ ...spec, action: "revise" });
}
new ResizeObserver(() => {
  document.body.style.setProperty("--composer-height", composer.offsetHeight + "px");
}).observe(composer);
function resizeFromEdge(grip, element, axis, apply, dragFactor = () => 1) {
  let drag = null;

  function limits(horizontal) {
    const style = getComputedStyle(element);
    return horizontal
      ? [parseFloat(style.minWidth), parseFloat(style.maxWidth)]
      : [parseFloat(style.minHeight), parseFloat(style.maxHeight)];
  }
  function size(horizontal) {
    const bounds = element.getBoundingClientRect();
    return horizontal ? bounds.width : bounds.height;
  }
  function resize(horizontal, value) {
    const [min, max] = limits(horizontal);
    apply(horizontal, Math.min(max, Math.max(min, value)) + "px");
  }
  function updateAccessibility() {
    if (!element.getClientRects().length) return;
    const horizontal = axis();
    const [min, max] = limits(horizontal);
    const fraction = max > min ? (size(horizontal) - min) / (max - min) : 0;
    grip.setAttribute("aria-orientation", horizontal ? "vertical" : "horizontal");
    grip.setAttribute("aria-valuenow", String(Math.round(100 * Math.min(1, Math.max(0, fraction)))));
  }
  new ResizeObserver(updateAccessibility).observe(element);
  window.addEventListener("resize", updateAccessibility);
  grip.onpointerdown = (event) => {
    if (event.button !== 0 || !event.isPrimary) return;
    event.preventDefault();
    grip.focus({ preventScroll: true });
    grip.setPointerCapture(event.pointerId);
    const horizontal = axis();
    drag = {
      horizontal,
      start: horizontal ? event.clientX : event.clientY,
      size: size(horizontal),
    };
  };
  grip.onpointermove = (event) => {
    if (!drag || !grip.hasPointerCapture(event.pointerId) || drag.horizontal !== axis()) return;
    const position = drag.horizontal ? event.clientX : event.clientY;
    resize(drag.horizontal, drag.size + (drag.start - position) * dragFactor());
  };
  grip.onlostpointercapture = () => { drag = null; };
  grip.onkeydown = (event) => {
    const horizontal = axis();
    const [min, max] = limits(horizontal);
    const current = size(horizontal);
    const sizes = {
      [horizontal ? "ArrowLeft" : "ArrowUp"]: current + 24,
      [horizontal ? "ArrowRight" : "ArrowDown"]: current - 24,
      Home: min,
      End: max,
    };
    if (!Object.hasOwn(sizes, event.key)) return;
    event.preventDefault();
    resize(horizontal, sizes[event.key]);
  };
}
resizeFromEdge(
  $("composer-grip"),
  $("brief"),
  () => false,
  (_, height) => { $("brief").style.height = height; },
  () => composer.hasAttribute("data-docked") ? 1 : 2,
);
resizeFromEdge(
  $("panel-grip"),
  panel,
  () => innerWidth > 700,
  (horizontal, size) => {
    const property = horizontal ? "--requested-detail-width" : "--requested-detail-height";
    document.body.style.setProperty(property, size);
  },
);
function proposalCriteria(proposal) {
  try {
    const criteria = JSON.parse(proposal?.refs.obligations ?? "null")?.obligations;
    return Array.isArray(criteria) ? criteria : null;
  } catch {
    return null;
  }
}
function criteriaView(criteria, previous = null) {
  const section = el("section"), list = el("ul");
  const before = new Map((previous ?? []).map((item) => [item.id, item]));
  for (const item of criteria) {
    const old = before.get(item.id);
    const changed = old && (old.scope !== item.scope || old.criterion !== item.criterion);
    const label = changed ? "Changed · " : previous && !old ? "Added · " : "";
    const row = el("li", label + item.scope + " · " + item.criterion);
    if (changed) row.append(el("div", "Previous · " + old.scope + " · " + old.criterion, "meta"));
    list.append(row);
    before.delete(item.id);
  }
  for (const item of before.values())
    list.append(el("li", "Removed · " + item.scope + " · " + item.criterion));
  section.append(el("h3", "Delivery criteria"), list);
  return section;
}
function deliveryView(delivery) {
  const labels = {
    queued: "Queued for planning",
    planning: "Planning",
    implementing: "Implementing",
    verifying: "Verifying",
    delivered: "Delivered",
    satisfied: "Criteria already satisfied",
    blocked: "Blocked",
    superseded: "Superseded",
  };
  const section = el("section");
  section.append(el("p", (labels[delivery.state] ?? readable(delivery.state)) + " · " + delivery.target));
  if (delivery.reason) section.append(el("p", delivery.reason));
  if (delivery.instance)
    section.append(btn(delivery.source ? "Inspect delivery commit " + delivery.source.slice(0, 12) : "Open delivery workflow",
      () => openNode("workflow:" + delivery.instance)));
  else if (delivery.source) section.append(el("code", delivery.source));
  return section;
}
function documentView(s, proposal, history) {
  const box = el("div"),
    select = el("select");
  select.setAttribute("aria-label", "Compare proposal");
  const prev = history
    .filter((h) => h.name === "propose" && h.sequence < proposal.sequence)
    .at(-1);
  const choices = [];
  if (prev) choices.push(["Previous proposal", prev.refs.draft, proposalCriteria(prev) ?? []]);
  if (s.base)
    choices.push(["Published base · r" + s.base.revision, s.base.body, s.base_obligations ?? []]);
  choices.push(["Full document", null]);
  for (const [name] of choices) select.add(new Option(name));
  const content = el("div");
  function render() {
    const [, base, previous] = choices[select.selectedIndex];
    content.replaceChildren(
      base === null
        ? markdown(proposal.refs.draft)
        : diff(base, proposal.refs.draft),
    );
    const criteria = proposalCriteria(proposal);
    if (criteria) {
      if (s.delivery_target) content.append(el("p", "Delivery target · " + s.delivery_target));
      content.append(criteriaView(criteria, previous));
    }
  }
  select.onchange = render;
  box.append(select, content);
  render();
  return box;
}
function proposalHistory(n) {
  const items = graph.nodes.filter((item) => item.kind === "draft" && item.id === n.id)
    .sort((a, b) => b.sequence - a.sequence);
  if (!items.length) return null;
  const list = el("ol", null, "dependency-list");
  for (const item of items) {
    const row = el("li");
    row.append(btn("Proposal · visit " + item.sequence + " · " + proposalDisposition(item),
      () => openNode(item.key)));
    list.append(row);
  }
  const drawer = fold("Proposal history · " + items.length, list);
  drawer.dataset.subjectHistory = "proposals";
  return drawer;
}
function revisionSources(revision) {
  const links = graph.edges.filter((edge) => edge.to === revision.key);
  const publication = graph.edges.find((edge) => edge.from === revision.key && edge.relation === "published" &&
    index.get(edge.to)?.kind === "publication");
  const source = links.find((edge) => edge.relation === "published") ?? (publication && graph.edges.find(
    (edge) => edge.to === publication.to && edge.relation === "published" &&
      ["interview", "workflow"].includes(index.get(edge.from)?.kind)));
  const change = source && index.get(source.from);
  const opened = change && graph.edges.find((edge) => edge.to === change.key && edge.relation === "opened");
  return {
    brief: opened && index.get(opened.from),
    change,
    approved: links.find((edge) => edge.relation === "approved as")?.from,
  };
}
function pinnedRevisionDetails(base, head) {
  const section = el("section");
  section.append(btn("Based on r" + base.revision, () => openNode(base.key)));
  if (!head || head.key === base.key) return section;
  section.append(" · ", btn("Current r" + head.revision, () => openNode(head.key)));
  const result = el("div");
  const compare = fold("Compare r" + base.revision + " with r" + head.revision, result);
  compare.dataset.subjectHistory = "pinned-comparison";
  compare.ontoggle = async () => {
    if (!compare.open || result.childElementCount) return;
    result.append(el("p", "Loading comparison…", "meta"));
    try {
      const [previous, latest] = await Promise.all([
        request(specRevisionPath(base)), request(specRevisionPath(head)),
      ]);
      if (compare.isConnected) result.replaceChildren(diff(previous.body, latest.body));
    } catch (error) {
      if (compare.isConnected) {
        result.replaceChildren(el("p", error.message), btn("Retry comparison", () => {
          result.replaceChildren();
          compare.ontoggle();
        }));
      }
    }
  };
  section.append(compare);
  return section;
}
function waitDetails(node, record) {
  const wait = record.wait ?? node.wait;
  const blockers = wait?.blockers ?? (record.blocked_by ? [record.blocked_by] : []);
  const body = el("section", null, "wait-details");
  if (blockers.length === 1) {
    const [blocker] = blockers;
    body.append(btn("Blocked by " + blocker.title, () => openNode(blocker.key, true)));
  } else if (blockers.length) {
    body.append(el("p", "Blocked by " + blockers.length + " prerequisites", "meta"));
    const links = el("div", null, "buttons");
    for (const blocker of blockers)
      links.append(btn(blocker.title, () => openNode(blocker.key, true)));
    body.append(links);
  } else if (waitLabels[wait?.kind]) {
    body.append(el("p", waitLabels[wait.kind], "meta"));
    if (wait.reason) body.append(el("p", wait.reason));
    if (wait.dispatch) body.append(btn("Open dispatch", () => openNode(wait.dispatch)));
    if (node.kind === "work") {
      for (const requirement of wait.prerequisites ?? [])
        body.append(btn(requirement.title, () => openNode(requirement.key, true)));
    }
  }
  return body.childElementCount ? body : null;
}
function revisionHistory(n, s) {
  const revisions = specRevisions(n);
  const content = el("div", null, "revision-history");
  const list = el("ol", null, "revision-list");
  for (const revision of revisions) {
    const row = el("li");
    if (revision.key === n.key) row.append(el("strong", "r" + revision.revision + " · Selected revision"));
    else row.append(btn("Open r" + revision.revision, () => openNode(revision.key, true)));
    const { brief, change, approved } = revisionSources(revision);
    if (brief) row.append(btn("Originating brief · " + brief.title, () => openNode(brief.key)));
    if (change) row.append(btn("Open change", () => openNode(change.key)));
    if (approved) row.append(btn("Open approved proposal", () => openNode(approved)));
    list.append(row);
  }
  content.append(list);
  const comparisons = revisions.filter((revision) => revision.key !== n.key);
  if (comparisons.length) {
    const select = el("select"),
      result = el("div");
    select.setAttribute("aria-label", "Compare specification revisions");
    select.add(new Option("Compare with another revision", ""));
    for (const revision of comparisons)
      select.add(new Option("Compare with r" + revision.revision, revision.key));
    let comparisonToken = 0;
    select.onchange = async () => {
      const token = ++comparisonToken;
      const base = index.get(select.value);
      result.replaceChildren();
      if (!base) return;
      result.append(el("p", "Loading comparison…", "meta"));
      try {
        const previous = await request(specRevisionPath(base));
        if (!select.isConnected || token !== comparisonToken) return;
        result.replaceChildren(el("p", "r" + base.revision + " → r" + n.revision, "meta"),
          diff(previous.body, s.body));
      } catch (error) {
        if (select.isConnected && token === comparisonToken)
          result.replaceChildren(el("p", error.message));
      }
    };
    content.append(select, result);
  }
  const drawer = fold("Revisions · " + revisions.length, content);
  drawer.dataset.subjectHistory = "revisions";
  return drawer;
}
function renderInterview(n, s) {
  const history = s.history ?? [],
    proposal = history.filter((h) => h.name === "propose").at(-1);
  if (n.kind === "brief") {
    detail.append(markdown(s.brief));
    if (index.has("interview:" + n.id))
      detail.append(btn("Open change", () => openNode("interview:" + n.id)));
    if (s.spec_ref)
      detail.append(btn("Open published specification", () => openNode(s.spec_ref)));
    return;
  }
  if (n.kind === "draft" && (n.sequence !== s.sequence || s.state !== "awaiting_review")) {
    const d = history.find((h) => h.name === "propose" && h.sequence === n.sequence);
    detail.append(el("p", proposalDisposition(n), "meta"));
    if (d) detail.append(documentView(s, d, history));
    const feedback = history.find((event) => event.name === "request-changes" && event.expected === n.sequence);
    if (feedback?.refs.changes) detail.append(fold("Requested changes", markdown(feedback.refs.changes)));
    if (index.has("interview:" + n.id))
      detail.append(btn("Open change", () => openNode("interview:" + n.id)));
    if (n.spec_ref)
      detail.append(btn("Open published specification", () => openNode(n.spec_ref)));
    return;
  }
  detail.append(
    el(
      "div",
      readable(s.archived ? "archived" : s.state) + " · visit " + s.sequence,
      "meta",
    ),
  );
  if (s.blocker) detail.append(el("p", s.blocker));
  if (s.state === "awaiting_answer") detail.append(markdown(s.questions));
  if (s.state === "awaiting_review" && proposal)
    detail.append(documentView(s, proposal, history));
  if (["assessing", "publishing"].includes(s.state)) {
    const last = history.at(-1);
    detail.append(
      markdown(
        last?.refs.answer ??
          last?.refs.changes ??
          proposal?.refs.draft ??
          s.brief,
      ),
    );
  }
  if (s.state === "published" && s.spec_ref)
    detail.append(
      btn(
        "Open published specification",
        () => openNode(s.spec_ref, true),
        "primary",
      ),
    );
  if (s.delivery) detail.append(deliveryView(s.delivery));
  if (s.actions.includes("archive")) {
    detail.append(
      btn("Archive failed interview", () =>
        submit({
          url: "interviews/" + enc(s.id) + "/archive",
          body: { expected: s.sequence },
          archive: true,
          id: s.id,
        }),
      ),
    );
  } else if (s.actions.length) {
    const buttons = el("div", null, "buttons");
    for (const action of s.actions) {
      if (action === "approve") {
        const url = "interviews/" + enc(s.id) + "/approve";
        const approve = btn("Approve this draft", () => submit({
          url,
          body: {
            operation_id: crypto.randomUUID(),
            expected: s.sequence,
            draft_revision: s.draft_revision,
          },
          id: s.id,
        }), "primary");
        approve.id = "approve-draft";
        approve.dataset.approval = signature([project, url, s.sequence]);
        updateApprovalButton(approve);
        buttons.append(approve);
      } else {
        const label = action === "answer" ? "Answer" : "Request changes";
        buttons.append(btn(label, () => attachResponse({
          action, id: s.id, sequence: s.sequence, title: s.title,
        })));
      }
    }
    detail.append(buttons);
  }
  const brief = markdown(s.brief);
  if (index.has("brief:" + n.id)) brief.append(btn("Open original brief", () => openNode("brief:" + n.id)));
  detail.append(fold("Brief", brief));
  const proposals = proposalHistory(n);
  if (proposals) detail.append(proposals);
  if (s.base) {
    const base = markdown(s.base.body);
    const ref = "telos:spec:" + s.base.spec_id + ":" + s.base.revision;
    if (index.has(ref)) base.append(btn("Open pinned revision", () => openNode(ref)));
    detail.append(fold("Pinned specification · r" + s.base.revision, base));
  }
  const transcript = el("div");
  for (const h of history) {
    transcript.append(
      el("h3", readable(h.name)),
      markdown(Object.values(h.refs).join("\n\n")),
    );
  }
  if (history.length) detail.append(fold("Interview transcript", transcript));
}
function subjectDetail(n, s) {
  const box = el("div");
  const wait = s.wait ?? n.wait;
  if (s.composer_pending) {
    box.append(el("p", s.composer_error ?? "Waiting for the controller to start this workflow.", "meta"));
    return box;
  }
  if (s.progress) {
    if (!wait) box.append(el("p", readable(n.state), "meta"));
    const failedRun = s.progress.failure && "run:" + s.progress.failure;
    const hasFailedRun = index.has(failedRun);
    for (const [label, value] of [
      ["Target", s.progress.target],
      ["Integrated commit", s.progress.integrated_commit],
      ["Outcome", s.progress.reason ?? s.progress.report ??
        (hasFailedRun ? "Executor failed." : s.progress.failure)],
    ]) {
      if (value) box.append(el("h2", label), el("p", value));
    }
    if (hasFailedRun) box.append(btn("Inspect failed run", () => openNode(failedRun)));
    if (s.planning_retry?.instance) {
      box.append(btn("Open planning retry", () => openNode("workflow:" + s.planning_retry.instance)));
    } else if (s.planning_retry?.available) {
      const url = "actualizations/" + enc(s.id) + "/retry";
      const button = btn("Retry planning", () => submit({ url, body: {}, planningRetry: true }));
      button.id = "retry-planning";
      button.dataset.url = url;
      updatePlanningRetryButton(button);
      box.append(button);
    }
    return box;
  }
  if (s.definition === "telos-implementation") {
    box.append(el("p", readable(n.state), "meta"));
    box.append(el("h2", "Delivery branch"), el("code", s.refs.delivery_branch.replace(/^refs\/heads\//, "")));
    box.append(el("p", "Base commit " + s.refs.base_commit.slice(0, 12), "meta"));
    return box;
  }
  if (!wait) box.append(el("p", readable(n.state), "meta"));
  if (n.kind === "work") {
    box.append(
      markdown(s.instructions),
      el("h2", "Acceptance criteria"),
      markdown(s.criteria),
    );
    if (s.acceptance) {
      box.append(el("h2", "Accepted"), markdown(s.acceptance.rationale));
      if (s.acceptance.authority)
        box.append(el("p", s.acceptance.authority, "meta"));
    }
  } else if (n.kind === "evidence") {
    box.append(el("h2", "Reference"), el("p", s.ref));
    if (s.note) box.append(markdown(s.note));
  } else if (n.kind === "activity") {
    if (s.blocker && !s.retry) box.append(el("p", s.blocker));
    const investigations = [...(s.data?.investigations ?? []), s.data?.recovery].filter(Boolean);
    if (investigations.length || s.data?.previous_attempts?.length) {
      const history = el("div");
      for (const attempt of s.data.previous_attempts ?? [])
        history.append(el("p", attempt.failure?.reason ?? "Previous attempt", "meta"));
      for (const entry of investigations)
        history.append(el("p", entry.finding?.refs?.report ?? entry.reason, "meta"));
      box.append(fold("Attempt history", history));
    }
    box.append(
      el(
        "p",
        [s.data?.visit, s.data?.actual_provider ?? s.data?.provider]
          .filter(Boolean)
          .join(" · "),
      ),
    );
    if (s.data?.result)
      box.append(el("h2", "Outcome"), markdown(s.data.result.outcome));
  } else if (n.kind === "run") {
    if (s.provider) box.append(el("p", s.provider));
    if (s.detail && (s.state === "failed" || !s.provider)) {
      box.append(el("h2", "Failure details"), el("p", s.detail));
    }
    if (s.result)
      box.append(
        el("h2", "Result"),
        markdown(s.result.outcome),
        formatRecord(s.result.refs ?? {}),
      );
    if (s.sessions?.length)
      box.append(
        el("h2", "Provider sessions"),
        ...s.sessions.map((t) =>
          el(
            "p",
            [t.provider, t.session_mode, t.session_handle]
              .filter(Boolean)
              .join(" · "),
          ),
        ),
      );
  } else {
    return formatRecord(s);
  }
  box.append(fold("Record details", formatRecord(s)));
  return box;
}
function formatRecord(record) {
  const box = el("div");
  for (const [k, v] of Object.entries(record)) {
    if (v == null) continue;
    box.append(el("h3", readable(k)));
    if (typeof v === "object")
      box.append(el("pre", JSON.stringify(v, null, 2)));
    else box.append(markdown(String(v)));
  }
  return box;
}
function attachResponse(target) {
  moveComposer(target);
}
function attachDecision(node, decision, choice) {
  const { request } = decision;
  const defaultChoice = request.choices.length === 1 ? request.choices[0] : null;
  attachResponse({
    action: "decision", id: decision.id, key: node.key, title: node.title,
    sequence: decision.visit, subject: request.subject, prompt: request.prompt,
    textLabel: request.text_label, choice: choice ?? defaultChoice,
  });
}
async function dropDecision(node) {
  const projectAtDrop = project;
  try {
    const decision = await request("decisions/" + enc(node.decision));
    if (project !== projectAtDrop || decision.status !== "open") return;
    await openNode(node.key);
    attachDecision(node, decision);
  } catch (error) {
    notice(error.message);
  }
}
function respondToDecision(decision, choice, text, draft) {
  const body = { expected: decision.sequence, choice: choice.id, operation_id: crypto.randomUUID() };
  if (decision.subject !== undefined) body.subject = decision.subject;
  if (text?.trim()) body.text = text;
  return submit({ url: "decisions/" + enc(decision.id) + "/response", body, decision: decision.id, draftKey: draft });
}
function renderDecision(node, decision) {
  const { request } = decision;
  const box = el("section");
  box.append(el("h2", "Waiting for you"), markdown(request.prompt));
  if (request.preview) box.append(markdown(request.preview));
  if (request.subject) {
    if (index.has(request.subject))
      box.append(btn("Open decision subject", () => openNode(request.subject)));
    else box.append(el("code", request.subject));
  }
  const actions = el("div", null, "buttons");
  actions.append(btn("Attach decision", () => attachDecision(node, decision)));
  for (const choice of request.choices) {
    const button = btn(choice.label, () => {
      if (choice.text !== "none") attachDecision(node, decision, choice);
      else respondToDecision({ id: decision.id, sequence: decision.visit, subject: request.subject }, choice);
    }, "primary");
    button.dataset.decisionResponse = decision.id;
    actions.append(button);
  }
  box.append(actions);
  detail.append(box);
  updateDecisionButtons();
}
async function refreshDetail() {
  const n = index.get(selected);
  if (!n) return;
  const token = ++detailToken;
  try {
    const baseRevision = pinnedSpec(n);
    const headRevision = baseRevision && index.get(specHeads.get(baseRevision.id));
    const pinnedState = [baseRevision?.key, headRevision?.key];
    const historyState = n.kind === "spec" ? specRevisions(n).map((revision) => [revision, revisionSources(revision)])
      : n.change ? graph.nodes.filter((item) => item.kind === "draft" && item.id === n.id) : null;
    const stamp = signature([n, connectionItems(n), historyState, pinnedState]);
    if (
      stamp === selectionStamp &&
      current &&
      !["assessing", "publishing", "running", "pending", "queued"].includes(
        current.state ?? current.status ?? n.state,
      )
    )
      return;
    const s = await request("nodes/" + enc(n.key));
    if (token !== detailToken || selected !== n.key) return;
    const neighbors = connectionItems(n);
    selectionStamp = stamp;
    const sig = signature([s, n.state, historyState, pinnedState]);
    const linksSig = signature(neighbors);
    const openDrawers = new Map(
      Array.from(detail.querySelectorAll("[data-connection-drawer]"),
        (drawer) => [drawer.dataset.connectionDrawer, drawer.open]),
    );
    if (sig === detailSig) {
      if (
        detail.lastElementChild?.dataset.links !== linksSig
      ) {
        const links = connections(neighbors, openDrawers);
        links.dataset.links = linksSig;
        detail.lastElementChild?.replaceWith(links);
      }
      return;
    }
    const expandedHistory = [...detail.querySelectorAll("details[data-subject-history][open]")]
      .map((drawer) => drawer.dataset.subjectHistory);
    const comparisonTarget = detail.querySelector('[aria-label="Compare specification revisions"]')?.value;
    detailSig = sig;
    current = s;
    $("kind").textContent = n.change ? "Change" : kindName[n.kind];
    $("subject-title").textContent = n.kind === "draft" ? "Proposed specification" : (n.brief_title || n.title);
    $("subject-title").hidden = false;
    detail.replaceChildren();
    if (baseRevision) detail.append(pinnedRevisionDetails(baseRevision, headRevision));
    const wait = waitDetails(n, s);
    if (wait) detail.append(wait);
    if (s.retry) {
      const actions = el("div", null, "buttons");
      if (s.retry.reason) actions.append(el("p", s.retry.reason, "meta"));
      actions.append(workflowRetryButton(s.retry));
      detail.append(actions);
    }
    if (s.operator_decision) renderDecision(n, s.operator_decision);
    if (["interview", "brief", "draft"].includes(n.kind)) renderInterview(n, s);
    else if (n.kind === "spec") {
      const implement = btn("Implement this revision", () => submit({
        url: "implementations",
        body: { operation_id: crypto.randomUUID(), spec_id: n.id, spec_revision: n.revision },
      }), "primary");
      implement.id = "implement-revision";
      implement.dataset.spec = n.id;
      implement.dataset.revision = n.revision;
      updateImplementationButton(implement);
      const actions = el("div", null, "buttons");
      if (!n.actualization) actions.append(implement);
      actions.append(btn("Revise specification", () => reviseSpec(n)));
      detail.append(
        el("p", "Revision " + s.revision, "meta"),
        actions,
        markdown(s.body),
      );
      detail.append(revisionHistory(n, s));
      if (s.obligations) detail.append(criteriaView(s.obligations));
      if (s.delivery) detail.append(deliveryView(s.delivery));
    } else detail.append(subjectDetail(n, s));
    for (const name of expandedHistory) {
      const drawer = detail.querySelector('details[data-subject-history="' + name + '"]');
      if (drawer) drawer.open = true;
    }
    const comparison = detail.querySelector('[aria-label="Compare specification revisions"]');
    if (comparison && comparisonTarget && [...comparison.options].some((option) => option.value === comparisonTarget)) {
      comparison.value = comparisonTarget;
      comparison.onchange();
    }
    if (s.id && ["draft", "interview"].includes(n.kind)) {
      const prefix = key("reply:" + s.id + ":");
      for (const savedKey of Object.keys(sessionStorage).filter((k) =>
        k.startsWith(prefix),
      )) {
        const suffix = savedKey.slice(prefix.length);
        if (!/^\d+$/.test(suffix) || Number(suffix) === s.sequence) continue;
        const text = read(sessionStorage, "reply:" + s.id + ":" + suffix, "");
        if (text)
          detail.append(
            fold("Your text from visit " + suffix, el("pre", text)),
          );
      }
    }
    const links = connections(neighbors, openDrawers);
    links.dataset.links = linksSig;
    detail.append(links);
  } catch (e) {
    if (token === detailToken) notice(e.message);
  }
}
let submitting = null;
const acknowledgedApprovals = new Set();
const acknowledgedPlanningRetries = new Set();
const acknowledgedDecisions = new Set();
const acknowledgedWorkflowRetries = new Set();
function workflowRetryKey(retry) {
  return signature([project, retry.action, retry.attempt, retry.visit]);
}
function workflowRetryButton(retry) {
  const button = btn("Retry", () => submit({
    url: "workflow/nodes/" + enc(retry.action) + "/retry",
    body: { expected: retry.visit, attempt: retry.attempt, operation_id: crypto.randomUUID() },
    workflowRetry: workflowRetryKey(retry),
  }));
  button.dataset.workflowRetry = workflowRetryKey(retry);
  if (!retry.available) button.dataset.unavailable = "";
  updateWorkflowRetryButtons([button]);
  return button;
}
function updateWorkflowRetryButtons(buttons = document.querySelectorAll("[data-workflow-retry]")) {
  const pending = submitting ?? read(sessionStorage, "pending", null);
  for (const button of buttons) {
    const key = button.dataset.workflowRetry;
    const matches = pending?.workflowRetry === key;
    const acknowledged = acknowledgedWorkflowRetries.has(key);
    button.disabled = !!pending || acknowledged || "unavailable" in button.dataset;
    button.setAttribute("aria-busy", String(matches && !!submitting && !acknowledged));
    button.textContent = acknowledged ? "Retry queued" : matches
      ? submitting ? "Queuing retry…" : "Retry awaiting confirmation" : "Retry";
  }
}
function updateDecisionButtons() {
  const pending = submitting ?? read(sessionStorage, "pending", null);
  for (const button of detail.querySelectorAll("[data-decision-response]")) {
    const id = button.dataset.decisionResponse;
    button.disabled = !!pending || acknowledgedDecisions.has(signature([project, id]));
    button.setAttribute("aria-busy", String(submitting?.decision === id));
  }
}
function updateApprovalButton(button = $("approve-draft")) {
  if (!button) return;
  const pending = submitting ?? read(sessionStorage, "pending", null);
  const approval = button.dataset.approval;
  const acknowledged = acknowledgedApprovals.has(approval);
  const matches = pending && signature([project, pending.url, pending.body.expected]) === approval;
  const busy = matches && !!submitting && !acknowledged;
  button.disabled = !!pending || acknowledged;
  button.setAttribute("aria-busy", String(!!busy));
  button.textContent = acknowledged ? "Approval sent" : busy ? "Approving…"
    : matches ? "Approval awaiting confirmation" : "Approve this draft";
}
function updateImplementationButton(button = $("implement-revision")) {
  if (!button) return;
  const pending = submitting ?? read(sessionStorage, "pending", null);
  const matches = pending?.url === "implementations" &&
    pending.body.spec_id === button.dataset.spec &&
    String(pending.body.spec_revision) === button.dataset.revision;
  button.disabled = !!pending;
  button.setAttribute("aria-busy", String(matches && !!submitting));
  button.textContent = matches
    ? submitting ? "Queuing implementation…" : "Implementation awaiting confirmation"
    : "Implement this revision";
}
function updatePlanningRetryButton(button = $("retry-planning")) {
  if (!button) return;
  const pending = submitting ?? read(sessionStorage, "pending", null);
  const matches = pending?.url === button.dataset.url;
  const acknowledged = acknowledgedPlanningRetries.has(signature([project, button.dataset.url]));
  const busy = matches && !!submitting && !acknowledged;
  button.disabled = !!pending || acknowledged;
  button.setAttribute("aria-busy", String(busy));
  button.textContent = acknowledged ? "Planning retry queued" : busy ? "Queuing planning…"
    : matches ? "Planning retry awaiting confirmation" : "Retry planning";
}
pendingRetry.onclick = () => {
  closeHeaderMenu(noticesMenu);
  const pending = read(sessionStorage, "pending", null);
  if (pending) submit(pending);
};
function retryBar(announce = true) {
  if (!read(sessionStorage, "pending", null)) return;
  pendingRetry.hidden = false;
  renderNotices();
  if (announce) notice("Submission awaiting acknowledgement.");
}
function releaseSubmission(item) {
  if (submitting !== item) return;
  submitting = null;
  pendingRetry.hidden = !read(sessionStorage, "pending", null);
  pendingRetry.disabled = false;
  renderNotices();
  updateApprovalButton();
  updateImplementationButton();
  updatePlanningRetryButton();
  updateWorkflowRetryButtons();
  updateDecisionButtons();
  updateComposer();
}
async function submit(item) {
  if (submitting) return;
  const prior = read(sessionStorage, "pending", null);
  if (prior && JSON.stringify(item) !== JSON.stringify(prior)) {
    retryBar();
    return;
  }
  submitting = item;
  pendingRetry.disabled = true;
  const projectAtSubmit = project;
  const selectionAtSubmit = selected;
  save(sessionStorage, "pending", item);
  updateApprovalButton();
  updateImplementationButton();
  updatePlanningRetryButton();
  updateWorkflowRetryButtons();
  updateDecisionButtons();
  updateComposer();
  try {
    const receipt = await request(item.url, item.body);
    if (item.url.endsWith("/approve")) {
      acknowledgedApprovals.add(signature([projectAtSubmit, item.url, item.body.expected]));
      updateApprovalButton();
    }
    if (item.planningRetry) {
      acknowledgedPlanningRetries.add(signature([projectAtSubmit, item.url]));
      updatePlanningRetryButton();
    }
    if (item.workflowRetry) {
      acknowledgedWorkflowRetries.add(item.workflowRetry);
      updateWorkflowRetryButtons();
    }
    if (item.decision) acknowledgedDecisions.add(signature([projectAtSubmit, item.decision]));
    if (project !== projectAtSubmit) return;
    if (item.archive) {
      save(sessionStorage, "pending", null);
      closePanel();
      notice("Interview archived.");
      releaseSubmission(item);
      if (busy) await busy;
      await refresh();
      return;
    }
    if (item.placement) {
      const key = item.url === "composer" ? receipt.node : "brief:" + item.id;
      positions[key] = item.placement;
      if (item.anchor) briefAnchor = { key, ...item.anchor };
      remember();
    }
    save(sessionStorage, "pending", null);
    const submittedText = item.body.brief ?? item.body.answer ?? item.body.changes ?? item.body.text;
    const sameTrigger = item.url !== "composer" || composerChoice === item.composerChoice;
    if (item.draftKey && sameTrigger && read(sessionStorage, item.draftKey, "") === submittedText) {
      save(sessionStorage, item.draftKey, null);
      if (draftKey(composeTarget) === item.draftKey) {
        if (composeTarget?.action === "new" || isReply(composeTarget) || item.decision) setComposer(null);
        else $("brief").value = "";
        saveDraftChoice();
      }
    }
    notice(item.workflowRetry ? "Retry queued." : item.planningRetry ? "Planning retry queued."
      : item.url === "implementations" ? "Implementation queued."
      : item.url === "composer" && receipt.state === "queued" ? "Submission queued."
      : item.url === "composer" && receipt.state === "blocked" ? "Workflow start blocked."
      : prior ? "Submission confirmed." : "");
    // The write is acknowledged. A slow read should never hold the submit lock.
    releaseSubmission(item);
    if (busy) await busy;
    await refresh();
    if (["interviews", "composer"].includes(item.url) && project === projectAtSubmit && selected === selectionAtSubmit)
      await openNode(receipt.node ?? "interview:" + item.id);
    if (item.url === "implementations" && project === projectAtSubmit && selected === selectionAtSubmit)
      await openNode("workflow:" + receipt.id);
    if (item.planningRetry && project === projectAtSubmit && selected === selectionAtSubmit)
      await openNode("workflow:" + receipt.instance);
  } catch (e) {
    if (project !== projectAtSubmit) return;
    if ([400, 404, 409, 413, 422].includes(e.status)) {
      save(sessionStorage, "pending", null);
      notice(e.message);
      if (item.url === "composer" && e.status === 409) await loadComposerCatalog();
      if (busy) await busy;
      await refresh();
    } else retryBar();
  } finally {
    releaseSubmission(item);
  }
}
composer.onsubmit = async (e) => {
  e.preventDefault();
  const brief = $("brief").value;
  if ($("composer-send").disabled) return;
  const target = composeTarget;
  const storageKey = draftKey(target);
  if (target?.action === "decision") {
    if (target.choice.text === "required" && !brief.trim()) return;
    await respondToDecision(target, target.choice, brief, storageKey);
    return;
  }
  if (!brief.trim()) return;
  if (isReply(target)) {
    const field = target.action === "answer" ? "answer" : "changes";
    await submit({
      url: "interviews/" + enc(target.id) + "/" + target.action,
      body: {
        operation_id: crypto.randomUUID(),
        expected: target.sequence,
        [field]: brief,
      },
      draftKey: storageKey,
      id: target.id,
    });
    return;
  }
  const trigger = selectedTrigger();
  if (!trigger) return;
  const { selection, trigger: triggerId, revision } = trigger;
  const body = { operation_id: crypto.randomUUID(), text: brief, selection, trigger: triggerId, revision };
  if (target?.action === "revise") body.spec = `telos:spec:${target.id}:${target.revision}`;
  let anchor, placement;
  if (!graph.nodes.length) {
    const bounds = composer.getBoundingClientRect();
    anchor = {
      x: (bounds.left + bounds.width / 2 - view.x) / view.z,
      y: (bounds.top + bounds.height / 2 - canvas.offsetTop - view.y) / view.z,
    };
    placement = { x: anchor.x - 104, y: anchor.y - 42 };
  }
  await submit({
    url: "composer",
    body,
    placement,
    anchor,
    draftKey: storageKey,
    composerChoice,
  });
};
$("brief").oninput = () => {
  save(sessionStorage, draftKey(composeTarget), $("brief").value);
  saveDraftChoice();
  if (composeTarget?.action === "decision") updateComposer();
};
$("new").onclick = () => setComposer(null, true);
$("composer-workflow").onchange = (event) => {
  composerChoice = event.target.value;
  save(sessionStorage, "composer_choice", composerChoice);
  saveDraftChoice();
  updateComposerRoute();
  updateComposer();
};
$("restore-draft").onclick = () => {
  const key = draftKey(composeTarget);
  const drafts = read(sessionStorage, "saved:" + key, []);
  if (!drafts.length) return;
  const restored = drafts.shift();
  const currentText = $("brief").value;
  if (currentText && currentText !== restored && !drafts.includes(currentText)) drafts.push(currentText);
  save(sessionStorage, "saved:" + key, drafts);
  save(sessionStorage, key, restored);
  setComposer(composeTarget, true, restored);
  saveDraftChoice();
};
$("needs-you").onclick = () => showDecisionList(!decisionListOpen);
$("close").onclick = closePanel;
$("minus").onclick = () => zoom(0.8);
$("plus").onclick = () => zoom(1.25);
$("fit").onclick = fit;
$("arrange-now").onclick = () => draw("always");
$("auto-layout").onclick = () => {
  automaticLayout = !automaticLayout;
  $("auto-layout").setAttribute("aria-pressed", String(automaticLayout));
  save(localStorage, "auto-layout", automaticLayout);
  if (automaticLayout) draw("always");
  else layoutPending = false;
};
canvasMenu.onchange = (event) => {
  const input = event.target;
  if (input.type !== "checkbox") return;
  if (Object.hasOwn(defaultVisibility, input.value)) {
    visibility[input.value] = input.checked;
    save(localStorage, "visibility", visibility);
  } else if (input !== showDependents && input !== showDispatches) return;
  draw("update");
};
function syncCanvasTools() {
  const height = canvasMenu.open && !canvasMenu.hidden ? Math.ceil(canvasTools.getBoundingClientRect().height) : 0;
  document.body.style.setProperty("--canvas-tools-height", height + "px");
}
canvasMenu.addEventListener("toggle", syncCanvasTools);
new ResizeObserver(syncCanvasTools).observe(canvasTools);
noticesMenu.addEventListener("toggle", () => {
  if (noticesMenu.open) renderNotices();
});
document.addEventListener("pointerdown", (event) => {
  if (noticesMenu.open && !noticesMenu.contains(event.target)) noticesMenu.open = false;
  if (decisionListOpen && !$("canvas-overview").contains(event.target)) showDecisionList(false);
});
canvas.onwheel = (e) => {
  e.preventDefault();
  zoom(Math.exp(-e.deltaY * 0.0015), e.clientX, e.clientY - canvas.offsetTop);
};
canvas.onpointerdown = (e) => {
  if (e.button !== 0) return;
  stopLayoutMotion(true);
  const node = e.target.closest(".node");
  pointers.set(e.pointerId, { x: e.clientX, y: e.clientY });
  if (pointers.size === 2) {
    pinch = distance();
    drag = null;
    composer.removeAttribute("data-spec-drop");
    muteClick = true;
    return;
  }
  const k = node?.dataset.key;
  const subject = index.get(k);
  drag = {
    id: e.pointerId,
    x: e.clientX,
    y: e.clientY,
    k,
    spec: subject?.kind === "spec" ? subject : null,
    decision: subject?.decision ? subject : null,
    moved: false,
  };
  if (drag.spec || drag.decision) drag.origin = { ...loc(k) };
  (node ?? canvas).setPointerCapture(e.pointerId);
};
function overComposer(event) {
  // Pointer capture keeps event.target on the node throughout the drag.
  return composer.contains(document.elementFromPoint(event.clientX, event.clientY));
}
function distance() {
  const [a, b] = pointers.values();
  return Math.max(1, Math.hypot(a.x - b.x, a.y - b.y));
}
canvas.onpointermove = (e) => {
  if (!pointers.has(e.pointerId)) return;
  pointers.set(e.pointerId, { x: e.clientX, y: e.clientY });
  if (pinch && pointers.size === 2) {
    const [a, b] = pointers.values(),
      d = distance();
    zoom(d / pinch, (a.x + b.x) / 2, (a.y + b.y) / 2 - canvas.offsetTop);
    pinch = d;
    return;
  }
  if (!drag || drag.id !== e.pointerId) return;
  const dx = e.clientX - drag.x,
    dy = e.clientY - drag.y;
  if (!drag.moved && Math.hypot(dx, dy) < 4) return;
  drag.moved = true;
  drag.x = e.clientX;
  drag.y = e.clientY;
  if (drag.spec || drag.decision) composer.dataset.specDrop = overComposer(e) ? "active" : "ready";
  if (drag.k) {
    const p = loc(drag.k);
    p.x += dx / view.z;
    p.y += dy / view.z;
    draw();
  } else {
    view.x += dx;
    view.y += dy;
    camera();
  }
};
canvas.onpointercancel = canvas.onpointerup = (e) => {
  const dropped = e.type === "pointerup" && drag?.id === e.pointerId &&
    drag.moved && (drag.spec || drag.decision) && overComposer(e) ? drag : null;
  pointers.delete(e.pointerId);
  muteClick = !!pinch || !!drag?.moved;
  pinch = null;
  drag = null;
  composer.removeAttribute("data-spec-drop");
  if (dropped) {
    positions[positionKey(dropped.k)] = dropped.origin;
    if (dropped.spec) reviseSpec(dropped.spec);
    else dropDecision(dropped.decision);
  }
  if (dropped || layoutPending) draw();
  remember();
  setTimeout(() => {
    muteClick = false;
  }, 0);
};
canvas.addEventListener("focusin", (event) => {
  const node = event.target.closest(".node:focus-visible");
  if (!node) return;
  const bounds = node.getBoundingClientRect();
  const hit = document.elementFromPoint(
    bounds.left + bounds.width / 2, bounds.top + bounds.height / 2,
  );
  if (node.contains(hit)) return;
  if (!panel.hidden && innerWidth <= 700) closePanel();
  focusNode(node.dataset.key);
});
canvas.onkeydown = (e) => {
  const b = e.target.closest(".node");
  if (
    !b ||
    !["ArrowRight", "ArrowLeft", "ArrowUp", "ArrowDown"].includes(e.key)
  )
    return;
  e.preventDefault();
  const k = b.dataset.key,
    p = loc(k),
    axis =
      e.key === "ArrowRight"
        ? [1, 0]
        : e.key === "ArrowLeft"
          ? [-1, 0]
          : e.key === "ArrowDown"
            ? [0, 1]
            : [0, -1];
  const options = canvasEdges
    .filter((t) => t.from === k || t.to === k)
    .map((t) => (t.from === k ? t.to : t.from))
    .filter((other) => shown.has(other))
    .map((other) => {
      const q = loc(other);
      return { other, score: (q.x - p.x) * axis[0] + (q.y - p.y) * axis[1] };
    })
    .filter((x) => x.score > 0)
    .sort((a, b) => a.score - b.score);
  if (options.length) {
    const target = options[0].other;
    focusNode(target);
    [...$("nodes").children]
      .find((x) => x.dataset.key === target)
      ?.focus({ preventScroll: true });
  }
};
function closeHeaderMenu(menu) {
  menu.open = false;
  menu.querySelector("summary").focus();
}
window.addEventListener("storage", (e) => {
  if (e.key !== key("notices") || e.storageArea !== localStorage) return;
  notices = read(localStorage, "notices", []);
  renderNotices();
});
window.addEventListener("keydown", (e) => {
  if (e.key !== "Escape") return;
  if (noticesMenu.open) closeHeaderMenu(noticesMenu);
  else if (decisionListOpen && $("canvas-overview").contains(e.target)) {
    showDecisionList(false);
    $("needs-you").focus();
  }
  else if (canvasMenu.open && canvasMenu.contains(e.target)) closeHeaderMenu(canvasMenu);
  else if (!panel.hidden && !composer.contains(e.target)) closePanel();
});
function renderDispatchControl() {
  const group = $("dispatch-controls");
  group.hidden = !controllerStatus;
  if (!controllerStatus) return;
  const status = $("dispatch-status");
  const button = $("set-dispatch-pause");
  const { paused, draining } = controllerStatus;
  const label = paused ? "Resume" : "Pause";
  const state = draining ? "Draining…" : paused ? "Paused" : "";
  if (status.textContent !== state) status.textContent = state;
  status.hidden = !state;
  if (button.textContent !== label) {
    button.textContent = label;
    button.setAttribute("aria-label", label + " dispatch");
  }
  button.disabled = changingDispatch || draining;
}
$("set-dispatch-pause").onclick = async () => {
  if (!controllerStatus || changingDispatch || controllerStatus.draining) return;
  changingDispatch = true;
  renderDispatchControl();
  try {
    await request("controller", { paused: !controllerStatus.paused });
  } catch (error) {
    notice(error.message);
  } finally {
    if (busy) await busy;
    await refresh();
    changingDispatch = false;
    renderDispatchControl();
  }
};

async function refresh() {
  if (busy) return busy;
  busy = (async () => {
    try {
      const next = await request("graph"),
        first = next.project !== project;
      controllerStatus = next.controller ?? null;
      renderDispatchControl();
      const stamp = signature([next.project, next.project_name, next.nodes, next.edges.map(signature).sort()]);
      if (!first && stamp === graphStamp) {
        if (selected && !current) await refreshDetail();
        return;
      }
      graphStamp = stamp;
      graph = next;
      if (first) {
        stopLayoutMotion();
        if (project) {
          history.replaceState(null, "", location.pathname);
          selected = "";
          current = null;
          briefAnchor = null;
          detailToken++;
          panel.hidden = true;
          execution.clear();
          pendingRetry.hidden = true;
          notice("");
        }
        const startupNotices = project ? [] : notices;
        project = next.project;
        composerTriggers = [];
        composerChoice = null;
        composerCatalogError = "";
        document.querySelector(".project-label").textContent =
          next.project_name ?? "Project canvas";
        visibility = { ...defaultVisibility, ...read(localStorage, "visibility", {}) };
        automaticLayout = read(localStorage, "auto-layout", true);
        layoutPending = false;
        $("auto-layout").setAttribute("aria-pressed", String(automaticLayout));
        canvasMenu.open = false;
        noticesMenu.open = false;
        showDecisionList(false);
        syncCanvasTools();
        notices = [...startupNotices, ...read(localStorage, "notices", [])];
        if (startupNotices.length) saveNotices();
        renderNotices();
        for (const input of canvasMenu.querySelectorAll("#visibility-options input[value]"))
          input.checked = !!visibility[input.value];
        specHeads = new Map();
        const saved = read(localStorage, "layout", {});
        positions = saved.positions ?? {};
        view = saved.view ?? {
          x: Math.max(28, canvas.clientWidth * 0.25 - 104),
          y: canvas.clientHeight * 0.46 - 42,
          z: 1,
        };
        // Restore the destination independently of the selected graph node.
        setComposer(read(sessionStorage, "compose_target", null));
        retryBar(false);
        await loadComposerCatalog(true);
      }
      draw(first ? undefined : "update");
      remember();
      if (first && location.hash) {
        const k = decodeURIComponent(location.hash.slice(1));
        if (index.has(k)) await openNode(k, true);
      } else if (selected) {
        updateExecution();
        await refreshDetail();
      }
    } catch (e) {
      notice(e.message);
    } finally {
      busy = false;
    }
  })();
  return busy;
}
await refresh();
setInterval(() => {
  if (!document.hidden && !drag) refresh();
}, 3500);
window.addEventListener("focus", refresh);
