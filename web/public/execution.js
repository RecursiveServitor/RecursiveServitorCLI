import { el } from "./document.js";

export const executionRelations = ["dispatch", "execution", "scheduled", "recorded", "prior attempt"];
const executionKinds = new Set(["activity", "execution", "run"]);
const liveStates = new Set(["provider", "job", "running", "starting", "submitting", "queued", "provider_error"]);
const finalStates = new Set(["finished", "failed", "stopped", "rejected"]);
const runId = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/;
const readable = (state) => state?.replaceAll("_", " ");
const duration = (start, end) => {
  if (start == null) return "";
  const seconds = Math.max(0, Math.floor(end - start));
  if (seconds >= 3600) return Math.floor(seconds / 3600) + "h " + Math.floor(seconds / 60) % 60 + "m";
  return (seconds >= 60 ? Math.floor(seconds / 60) + "m " : "") + seconds % 60 + "s";
};

export function executionTracks(graph, index, selected) {
  const subject = index.get(selected);
  if (!subject || !["workflow", "interview", "work", ...executionKinds].includes(subject.kind)) return null;
  const outgoing = new Map(), incoming = new Map();
  for (const edge of graph.edges) {
    if (!outgoing.has(edge.from)) outgoing.set(edge.from, []);
    if (!incoming.has(edge.to)) incoming.set(edge.to, []);
    outgoing.get(edge.from).push(edge);
    incoming.get(edge.to).push(edge);
  }
  function related(start, links, relations, end) {
    const seen = new Set([start.key]), queue = [start];
    for (const node of queue) {
      for (const edge of links.get(node.key) ?? []) {
        const next = index.get(edge[end]);
        if (!relations.includes(edge.relation) || !next || next.archived || seen.has(next.key)) continue;
        seen.add(next.key);
        queue.push(next);
      }
    }
    return queue;
  }
  const ancestry = related(subject, incoming, executionRelations, "from");
  const owningAction = ancestry.find((node) => node.kind === "activity");
  const owner = ancestry.find((node) => node.kind === "workflow" || node.kind === "interview") ?? subject;
  const parents = related(owner, incoming, ["planned", "started"], "from");
  const deliveryRoot = parents.find((node) => ["parent", "batch"].includes(node.delivery_role));
  const delivery = deliveryRoot ?? parents[parents.length - 1];
  const branches = related(subject, outgoing, ["planned", "started"], "to");
  const tracks = branches.map((node) => {
    const trace = related(node, outgoing, executionRelations, "to");
    // All trace edges are recorded. Current live runs take precedence over older receipts.
    const runs = trace.filter((item) => item.kind === "run" && runId.test(item.id)).reverse()
      .sort((a, b) => Number(liveStates.has(b.state)) - Number(liveStates.has(a.state)));
    const prior = new Set(trace.flatMap((item) => (outgoing.get(item.key) ?? [])
      .filter((edge) => edge.relation === "prior attempt").map((edge) => edge.to)));
    runs.sort((a, b) => Number(prior.has(a.key)) - Number(prior.has(b.key)));
    const action = trace.findLast((item) => item.kind === "activity" &&
      (item.sequence === node.sequence || node.kind === "work"));
    const stage = node.kind === "run" ? owningAction ?? owner : node;
    const currentVisit = stage === owningAction && stage.sequence === owner.sequence;
    return { key: node.key, title: node.title, stage: readable(stage.recovery_state ?? stage.visit ?? stage.state),
      stageStart: currentVisit ? owner.stage_started_at : stage.stage_started_at ?? stage.started_at,
      terminal: stage.terminal || finalStates.has(node.state),
      runs: runs.map((item) => ({ id: item.id, label: item.title })),
      checkpoint: action?.checkpoint ?? node.checkpoint ?? (node.kind === "run" ? owningAction?.checkpoint : undefined),
      candidate: node.candidate };
  });
  return { tracks, start: delivery.started_at,
    end: delivery.terminal ? delivery.stage_started_at : undefined,
    overallLabel: deliveryRoot ? "Delivery" : "Workflow" };
}

export function createExecutionInspector(root, request) {
  const title = el("h2", "Execution");
  title.id = "execution-title";
  const timing = el("p", null, "meta");
  const checkpoint = el("p", null, "meta");
  const tracks = el("div", null, "execution-tracks");
  const picker = (label) => {
    const select = el("select");
    select.setAttribute("aria-label", label);
    return select;
  };
  const runs = picker("Execution run");
  const attempts = picker("Provider attempt");
  const status = el("p", null, "meta");
  const follow = el("input");
  follow.type = "checkbox";
  follow.checked = true;
  const followLabel = el("label", "Follow output");
  followLabel.prepend(follow);
  const output = el("pre");
  output.tabIndex = 0;
  output.setAttribute("aria-label", "Execution output");
  root.append(title, timing, checkpoint, tracks, runs, attempts, status, followLabel, output);

  let key, model, open, currentRun, pinnedRun, pinnedAttempt, attempt, cursor = 0;
  let timer, pending, lastSeen;
  const setText = (node, text) => { if (node.textContent !== text) node.textContent = text; };
  function options(select, choices, value) {
    const stamp = JSON.stringify(choices);
    if (select.dataset.options !== stamp) {
      select.dataset.options = stamp;
      select.replaceChildren(...choices.map(([id, name]) => {
        const option = el("option", name);
        option.value = id;
        return option;
      }));
    }
    select.value = value;
  }
  function clocks() {
    if (!model || root.hidden) return;
    const track = model.tracks[0], now = Date.now() / 1000;
    setText(timing, [track.stage,
      !track.terminal && track.stageStart != null ? "Stage " + duration(track.stageStart, now) : "",
      attempt ? "Attempt " + duration(attempt.started_at, attempt.ended_at ?? now) : "",
      model.start != null ? model.overallLabel + " " + duration(model.start, model.end ?? now) : "",
    ].filter(Boolean).join(" · "));
  }
  function resetOutput() {
    clearTimeout(timer);
    pending = null;
    cursor = 0;
    attempt = null;
    lastSeen = null;
    output.replaceChildren();
    setText(status, "");
  }
  async function poll() {
    if (!currentRun || pending || root.hidden || document.hidden) return;
    clearTimeout(timer);
    const flight = pending = {};
    let delay = 1000;
    const target = pinnedAttempt || "latest";
    try {
      const prefix = "runs/" + currentRun + "/progress?attempt=" + target + "&after=";
      let page = await request(prefix + cursor);
      if (pending !== flight) return;
      if (cursor && page.attempt?.attempt_id !== attempt?.attempt_id) page = await request(prefix + "0");
      if (pending !== flight) return;
      if (page.gap || page.attempt?.attempt_id !== attempt?.attempt_id) output.replaceChildren();
      attempt = page.attempt;
      cursor = page.cursor;
      if (page.gap) output.append("Earlier output is unavailable.\n");
      for (const event of page.events) {
        const time = new Date(event.at * 1000).toLocaleTimeString();
        output.append(time + "  " + (event.truncated ? "Progress output reached its retention limit." : event.text) + "\n");
      }
      lastSeen = Date.now();
      if (follow.checked && page.events.length) output.scrollTop = output.scrollHeight;
      attempts.hidden = page.attempts.length < 2;
      options(attempts, [["latest", "Latest attempt"], ...page.attempts.map((item, i) =>
        [item.attempt_id, item.provider + " · Attempt " + (page.attempts.length - i)])], target);
      setText(status, !attempt ? "Waiting for a provider attempt" :
        attempt.provider + (output.firstChild ? "" :
          attempt.ended_at == null ? " · No output received yet" : " · No progress output recorded") +
        (attempt.exit_status != null ? " · Exit " + attempt.exit_status : ""));
      delay = page.more ? 0 : finalStates.has(page.state) ? null : 1000;
    } catch {
      if (pending === flight) setText(status, lastSeen ?
        "Progress unavailable · Last read " + new Date(lastSeen).toLocaleTimeString() : "Progress unavailable");
      delay = 3000;
    } finally {
      if (pending === flight) {
        pending = null;
        clocks();
        if (delay !== null) timer = setTimeout(poll, delay);
      }
    }
  }
  function selectRun() {
    const available = model.tracks[0].runs;
    if (pinnedRun && !available.some((item) => item.id === pinnedRun)) pinnedRun = "";
    const next = pinnedRun || available[0]?.id;
    options(runs, [["", "Current run"], ...available.map((item, i) =>
      [item.id, item.label + " · Run " + (available.length - i)])], pinnedRun || "");
    runs.hidden = available.length < 2;
    if (currentRun !== next) {
      currentRun = next;
      pinnedAttempt = "";
      attempts.hidden = true;
      resetOutput();
      poll();
    }
    for (const node of [output, status, followLabel]) node.hidden = !next;
  }
  runs.onchange = () => { pinnedRun = runs.value; selectRun(); };
  attempts.onchange = () => {
    pinnedAttempt = attempts.value;
    resetOutput();
    poll();
  };
  document.addEventListener("visibilitychange", () => { if (!document.hidden) poll(); });
  setInterval(clocks, 1000);
  return {
    clear() {
      root.hidden = true;
      model = key = currentRun = pinnedRun = pinnedAttempt = null;
      resetOutput();
    },
    show(selection, next, openNode) {
      if (!next) { this.clear(); return; }
      if (selection !== key) this.clear();
      key = selection;
      open = openNode;
      root.hidden = false;
      const track = next.tracks[0];
      const summaries = next.tracks.slice(1).map(({ key, title, stage }) => [key, title, stage]);
      const stamp = JSON.stringify(summaries);
      if (tracks.dataset.tracks !== stamp) {
        tracks.dataset.tracks = stamp;
        tracks.replaceChildren(...summaries.map(([id, name, state]) => {
          const button = el("button", name + " · " + state);
          button.type = "button";
          button.onclick = () => open(id);
          return button;
        }));
      }
      model = next;
      checkpoint.hidden = !track.checkpoint && !track.candidate;
      setText(checkpoint, track.candidate ? "Candidate · " + track.candidate :
        track.checkpoint ? "Checkpoint · " + track.checkpoint : "");
      selectRun();
      clocks();
    },
  };
}
