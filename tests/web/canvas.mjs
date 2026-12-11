import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { test, after } from "node:test";
import { bounded, cli, startServer } from "./fixture.mjs";

const graphUrl = "**/api/graph";
const artifacts = resolve(process.env.TEST_ARTIFACTS_DIR ?? "test-results");
let browser;

async function getBrowser() {
  if (browser?.isConnected()) return browser;
  const { chromium } = await import(process.env.PLAYWRIGHT_MODULE ?? "playwright");
  const options = process.env.PLAYWRIGHT_CONFIG
    ? JSON.parse(readFileSync(process.env.PLAYWRIGHT_CONFIG, "utf8")).browser.launchOptions
    : {};
  browser = await chromium.launch({ timeout: 15000, ...options });
  return browser;
}

after(async () => {
  if (browser) await bounded(browser.close(), 10000, "Chromium did not close");
});

function scenario(name, run) {
  test(name, { timeout: 180000 }, async () => {
    const dir = mkdtempSync(join(tmpdir(), "telos-canvas-"));
    const env = { ...process.env, XDG_STATE_HOME: join(dir, "state") };
    const servers = [];
    const start = async (cwd = dir) => {
      const server = await startServer(cwd, env);
      servers.push(server);
      return server.url;
    };
    const errors = [];
    let ctx, failure;
    try {
      ctx = await (await getBrowser()).newContext();
      ctx.setDefaultTimeout(12000);
      ctx.on("page", page => page.on("pageerror", error => errors.push(error.message)));
      await ctx.tracing.start({ screenshots: true, snapshots: true, sources: true });
      await run({ ctx, dir, env, start });
      assert.deepEqual(errors, []);
    } catch (error) {
      failure = error;
      throw error;
    } finally {
      const problems = [];
      if (ctx) {
        try {
          if (failure) {
            mkdirSync(artifacts, { recursive: true });
            const tracePath = join(artifacts, name + ".zip");
            await bounded(ctx.tracing.stop({ path: tracePath }), 10000, "Saving Chromium trace timed out");
          } else {
            await bounded(ctx.tracing.stop(), 10000, "Stopping Chromium trace timed out");
          }
        } catch (error) {
          problems.push(error);
        }
        try {
          await bounded(ctx.close(), 10000, "Closing browser fixture timed out");
        } catch (error) {
          problems.push(error);
        }
      }
      for (const result of await Promise.allSettled(servers.map(server => server.stop()))) {
        if (result.status === "rejected") problems.push(result.reason);
      }
      rmSync(dir, { recursive: true, force: true });
      if (problems.length) {
        if (!failure) throw new AggregateError(problems, "Browser fixture cleanup failed");
        for (const problem of problems) console.error(problem.message);
      }
    }
  });
}

async function openCanvas(page) {
  const menu = page.locator("#canvas-menu");
  if (!(await menu.evaluate((element) => element.open))) await menu.locator("summary").click();
}
async function openNotices(page) {
  const menu = page.locator("#notices");
  if (!(await menu.evaluate((element) => element.open))) await menu.locator("summary").click();
}
async function retrySubmission(page) {
  await openNotices(page);
  await page.getByRole("button", { name: "Retry submission", exact: true }).click();
}

// These scenarios exercise visits started by the original interview API.
async function routeLegacyInterviewStarts(page) {
  const legacy = async (route) => {
    const request = route.request();
    if (request.method() !== "POST") return route.fallback();
    const { operation_id: id, text: brief, spec } = request.postDataJSON();
    const pinned = spec?.split(":");
    const body = pinned ? { id, brief, spec_id: pinned[2], expected_revision: Number(pinned[3]) }
      : { id, brief, title: brief.trim().split("\n")[0].slice(0, 100) };
    const response = await route.fetch({ url: new URL("/api/interviews", request.url()).href, postData: body });
    const receipt = await response.json();
    await route.fulfill({ response, json: response.ok() ? { node: receipt.node ?? "interview:" + receipt.id, ...receipt } : receipt });
  };
  await page.route("**/api/composer", legacy);
  return () => page.unroute("**/api/composer", legacy);
}

test("rejects a broken Git project on startup", () => {
  const dir = mkdtempSync(join(tmpdir(), "telos-startup-"));
  const env = { ...process.env, XDG_STATE_HOME: join(dir, "state") };
  try {
    const broken = join(dir, "broken-project");
    mkdirSync(join(broken, ".git"), { recursive: true });
    const failure = spawnSync(cli, ["web"], {
      cwd: broken,
      env,
      encoding: "utf8",
      timeout: 5000,
    });
    assert.equal(failure.status, 1);
    assert.equal(failure.stdout, "");
    assert.match(
      failure.stderr,
      /^servitor web: Cannot open the Git project .*git status.*\n$/,
    );
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

scenario("interview-drafts-replay-and-evidence", async ({ ctx, dir, env, start }) => {
  function call(...args) {
    const text = execFileSync(cli, args, {
      cwd: dir,
      env,
      encoding: "utf8",
    }).trim();
    return text ? JSON.parse(text.split("\n")[0]) : null;
  }
  function transition(id, seq, name, refs) {
    const path = join(dir, "refs");
    writeFileSync(path, JSON.stringify(refs));
    call(
      "workflow",
      "transition",
      "apply",
      "--id",
      id,
      "--expected",
      String(seq),
      "--name",
      name,
      "--operation-id",
      name + "-" + seq,
      "--refs-file",
      path,
    );
  }
  const url = await start();
  const page = await ctx.newPage();
  await routeLegacyInterviewStarts(page);
  await page.goto(url);
  const composer = page.locator("#composer");
  await composer.waitFor();
  const viewport = page.viewportSize();
  const centered = await composer.boundingBox();
  assert.ok(Math.abs(centered.x + centered.width / 2 - viewport.width / 2) < 3);
  const canvas = await page.locator("#canvas").boundingBox();
  assert.ok(Math.abs(centered.y + centered.height / 2 - (canvas.y + canvas.height / 2)) < 2);
  await composer.locator("textarea").evaluate((field) => { field.dataset.original = "yes"; });
  await page.getByLabel("What do you want to build?").fill("Loan renewals");
  const submitBrief = composer.getByRole("button", { name: "Submit brief", exact: true });
  const submitBounds = await submitBrief.boundingBox();
  const arrowBounds = await submitBrief.locator("svg path").boundingBox();
  assert.ok(arrowBounds.height >= 16);
  assert.ok(Math.abs(arrowBounds.x + arrowBounds.width / 2 - (submitBounds.x + submitBounds.width / 2)) < 1);
  assert.ok(Math.abs(arrowBounds.y + arrowBounds.height / 2 - (submitBounds.y + submitBounds.height / 2)) < 1);
  await submitBrief.click();
  await page.waitForFunction(() => location.hash.startsWith("#interview"));
  await page.waitForFunction(() => {
    const composer = document.querySelector("#composer[data-docked]");
    const bounds = composer?.getBoundingClientRect();
    return bounds && Math.abs(innerHeight - bounds.bottom - 14) < 2;
  });
  assert.equal(await page.locator("textarea").count(), 1);
  assert.equal(await composer.locator("textarea").getAttribute("data-original"), "yes");
  const panel = page.locator("#panel");
  const panelBounds = await panel.boundingBox();
  const docked = await composer.boundingBox();
  assert.ok(Math.abs(viewport.height - panelBounds.y - panelBounds.height - 14) < 2);
  assert.ok(docked.x + docked.width < panelBounds.x);
  const panelGrip = page.getByRole("separator", { name: "Resize details panel" });
  const panelHandle = await panelGrip.boundingBox();
  await page.mouse.move(panelHandle.x + panelHandle.width / 2, panelHandle.y + panelHandle.height / 2);
  await page.mouse.down();
  await page.mouse.move(panelHandle.x + panelHandle.width / 2 - 72, panelHandle.y + panelHandle.height / 2);
  await page.mouse.up();
  const wider = await panel.boundingBox();
  assert.ok(Math.abs(wider.width - panelBounds.width - 72) < 2);
  assert.ok(Math.abs(wider.x + wider.width - (panelBounds.x + panelBounds.width)) < 2);
  const movedComposer = await composer.boundingBox();
  assert.ok(movedComposer.x + movedComposer.width < wider.x);
  await panelGrip.press("ArrowRight");
  assert.ok(Math.abs((await panel.boundingBox()).width - wider.width + 24) < 2);
  const grip = page.getByRole("separator", { name: "Resize textbox" });
  const handle = await grip.boundingBox();
  const textbox = composer.locator("textarea");
  const initialHeight = (await textbox.boundingBox()).height;
  await page.mouse.move(handle.x + handle.width / 2, handle.y + handle.height / 2);
  await page.mouse.down();
  await page.mouse.move(handle.x + handle.width / 2, handle.y + handle.height / 2 - 56);
  await page.mouse.up();
  assert.ok(Math.abs((await textbox.boundingBox()).height - initialHeight - 56) < 2);
  const resized = await composer.boundingBox();
  assert.ok(Math.abs(resized.y + resized.height - (docked.y + docked.height)) < 2);
  await grip.press("Home");
  assert.ok(Math.abs((await textbox.boundingBox()).height - 46) < 2);
  assert.equal(await page.locator('.node[data-kind="brief"]').count(), 0);
  const brief = await page.locator('.node[data-kind="interview"]').first().boundingBox();
  assert.ok(Math.abs(brief.x + brief.width / 2 - (centered.x + centered.width / 2)) < 2);
  assert.ok(Math.abs(brief.y + brief.height / 2 - (centered.y + centered.height / 2)) < 2);
  const id = decodeURIComponent(new URL(page.url()).hash.slice(1)).slice(10);
  const detailUrl = "**/api/nodes/" + encodeURIComponent("interview:" + id);
  let linkAdded = false,
    runState = "queued";
  await page.route(graphUrl, async (route) => {
    const response = await route.fetch();
    const json = await response.json();
    if (runState) {
      json.nodes.push(
        { key: "action:fixture", kind: "activity", title: "Assessing", state: "running" },
        { key: "run:fixture", kind: "run", title: "Codex", state: runState },
        { key: "work:isolated", kind: "work", title: "Isolated task", state: "open" },
      );
      json.edges.push(
        { from: "interview:" + id, to: "action:fixture", relation: "dispatch" },
        { from: "action:fixture", to: "run:fixture", relation: "scheduled" },
      );
    }
    if (linkAdded)
      json.edges.push({
        from: "interview:" + id,
        to: "brief:" + id,
        relation: "Related brief",
      });
    await route.fulfill({ response, json });
  });
  await page.route(detailUrl, async (route) => {
    const response = await route.fetch();
    const entries = Object.entries(await response.json()).sort(([a], [b]) =>
      a.localeCompare(b),
    );
    const json = Object.fromEntries(linkAdded ? entries.reverse() : entries);
    await route.fulfill({ response, json });
  });
  const runNode = page.locator('.node[data-key="run:fixture"]');
  const interviewNode = page.locator('.node[data-kind="interview"]');
  const visibility = page.locator("#canvas-menu > summary");
  const activityFilter = page.getByLabel("Activity", { exact: true });
  const activeFilter = page.getByLabel("Show active", { exact: true });
  await openCanvas(page);
  await activityFilter.check();
  await visibility.press("Escape");
  await runNode.getByText("queued", { exact: true }).waitFor();
  const actionNode = page.locator('.node[data-key="action:fixture"]');
  const isolated = page.locator('.node[data-key="work:isolated"]');
  assert.equal(await isolated.locator(".port:visible").count(), 0);
  assert.equal(await runNode.getAttribute("data-ports"), "left");
  assert.equal(await page.locator(".node[data-running]").count(), 0);

  await page.evaluate(() => {
    const key = Object.keys(localStorage).find((key) => key.endsWith(":layout"));
    const layout = JSON.parse(localStorage.getItem(key));
    const { x, y } = layout.positions["action:fixture"];
    layout.positions["run:fixture"] = { x, y: y + 230 };
    localStorage.setItem(key, JSON.stringify(layout));
  });
  await page.reload();
  await actionNode.locator(".port-bottom").waitFor();
  await runNode.locator(".port-top").waitFor();
  assert.equal(await runNode.locator(".port:visible").count(), 1);
  assert.deepEqual(await page.evaluate(() => {
    const edge = [...document.querySelectorAll("#edges path")]
      .find((path) => path.textContent === "scheduled");
    const start = edge.getPointAtLength(0);
    const end = edge.getPointAtLength(edge.getTotalLength());
    const source = document.querySelector('[data-key="action:fixture"]');
    const target = document.querySelector('[data-key="run:fixture"]');
    return [start.x, start.y, end.x, end.y].map(Math.round).map((part, i) =>
      part - Math.round([
        source.offsetLeft + source.offsetWidth / 2,
        source.offsetTop + source.offsetHeight,
        target.offsetLeft + target.offsetWidth / 2,
        target.offsetTop,
      ][i]),
    );
  }), [0, 0, 0, 0]);
  runState = "provider";
  await interviewNode.getByText("Interpreter running", { exact: true }).waitFor();
  assert.equal(await page.locator(".node[data-running]").count(), 1);
  await runNode.waitFor({ state: "hidden" });
  assert.equal(await interviewNode.getAttribute("data-running"), "");
  await openCanvas(page);
  await activeFilter.check();
  await activityFilter.uncheck();
  await visibility.press("Escape");
  assert.equal(await page.locator(".node[data-running]").count(), 1);
  const outline = runNode.locator(".running-outline");
  assert.equal(
    await outline.locator("rect").evaluate((rect) => getComputedStyle(rect).animationName),
    "run-outline",
  );
  await page.emulateMedia({ reducedMotion: "reduce" });
  await outline.waitFor({ state: "hidden" });
  assert.equal(await runNode.getAttribute("data-running"), "");
  await page.emulateMedia({ reducedMotion: "no-preference" });
  runState = "finished";
  await runNode.waitFor({ state: "hidden" });
  await actionNode.locator(".port-bottom").waitFor({ state: "hidden" });
  runState = null;
  transition(id, 0, "ask", {
    questions: [
      "Please decide.",
      "",
      "1. **Baseline:** How many days?",
      "",
      "2. **Target:** Which platform?",
      "   - Browser",
      "   - Desktop",
      "",
      "3. **Core match:** Confirm the rules.",
      "   1. Collect resources.",
      "   2. Build a base.",
      "",
      "Send one answer.",
    ].join("\n"),
  });
  const questions = page.locator("#detail > .doc").first();
  const top = questions.locator(":scope > ol > li");
  await top.nth(2).waitFor();
  await interviewNode.getByText("Waiting for your answer", { exact: true }).waitFor();
  assert.equal(await page.locator(".node[data-running]").count(), 0);
  assert.equal(await questions.locator(":scope > ol").count(), 1);
  assert.equal(await top.count(), 3);
  assert.deepEqual(await top.nth(1).locator("ul > li").allTextContents(), [
    "Browser",
    "Desktop",
  ]);
  assert.equal(await top.nth(2).locator("ol > li").count(), 2);
  assert.equal(await questions.locator(":scope > p").last().textContent(), "Send one answer.");
  const idleBrief = composer.getByRole("textbox", { name: "What do you want to build?" });
  await idleBrief.fill("Unsent new brief.");
  await page.setViewportSize({ width: 360, height: 320 });
  await page.getByRole("button", { name: "Answer", exact: true }).click();
  const answer = composer.getByLabel("Answer", { exact: true });
  assert.equal(await composer.getByText("Please decide.").count(), 0);
  for (const viewport of [{ width: 360, height: 320 }, { width: 667, height: 375 }]) {
    await page.setViewportSize(viewport);
    await grip.press("End");
    await page.waitForFunction(() => {
      const box = document.querySelector("#composer").getBoundingClientRect();
      const header = document.querySelector("header").getBoundingClientRect();
      const panel = document.querySelector("#panel").getBoundingClientRect();
      const scroller = document.querySelector("#panel-scroll");
      return box.top >= header.bottom && panel.bottom <= box.top && scroller.clientHeight >= 40;
    });
  }
  await grip.press("Home");
  await page.setViewportSize(viewport);
  await answer.fill("Seven days.");
  await answer.evaluate((field) => field.setSelectionRange(2, 5));
  linkAdded = true;
  await page
    .locator("#detail button")
    .filter({ hasText: "Related brief" })
    .waitFor({ state: "attached" });
  assert.deepEqual(
    await answer.evaluate((field) => [
      document.activeElement === field,
      field.selectionStart,
      field.selectionEnd,
    ]),
    [true, 2, 5],
  );
  await panel.getByText("Brief", { exact: true }).click();
  await panel.getByRole("button", { name: "Open original brief" }).click();
  await page.waitForFunction(() => decodeURIComponent(location.hash).startsWith("#brief:"));
  assert.equal(await answer.inputValue(), "Seven days.");
  await composer.getByRole("button", { name: "Open interview Loan renewals" }).click();
  await questions.getByText("Please decide.", { exact: true }).waitFor();
  assert.equal(await answer.inputValue(), "Seven days.");
  await page.unroute(graphUrl);
  await page.unroute(detailUrl);
  await page.route(
    "**/answer",
    async (route) => {
      await route.fetch();
      await route.abort("failed");
    },
    { times: 1 },
  );
  await page.getByRole("button", { name: "Submit answer" }).click();
  await page.locator("#notice")
    .getByText("Submission awaiting acknowledgement.", { exact: false })
    .waitFor();
  await page.reload();
  let releaseGraph;
  const holdGraph = new Promise((resolve) => { releaseGraph = resolve; });
  let holdNextGraph = false;
  const delayAcknowledgedRefresh = async (route) => {
    if (!holdNextGraph) return route.continue();
    holdNextGraph = false;
    const response = await route.fetch();
    await holdGraph;
    await route.fulfill({ response });
  };
  await page.route(graphUrl, delayAcknowledgedRefresh);
  await page.route("**/answer", async (route) => {
    const response = await route.fetch();
    holdNextGraph = true;
    await route.fulfill({ response });
  }, { times: 1 });
  const rejectSyntheticBrief = async (route) => {
    if (route.request().method() !== "POST") return route.fallback();
    await route.fulfill({ status: 400, json: { message: "Synthetic brief request" } });
  };
  await page.route("**/api/composer", rejectSyntheticBrief);
  try {
    await retrySubmission(page);
    await idleBrief.waitFor();
    assert.equal(await idleBrief.inputValue(), "Unsent new brief.");
    const [post] = await Promise.all([
      page.waitForRequest((request) =>
        request.method() === "POST" && request.url().endsWith("/api/composer"),
      ),
      submitBrief.click(),
    ]);
    assert.equal(post.postDataJSON().text, "Unsent new brief.");
  } finally {
    releaseGraph();
  }
  await page.locator("#notice").getByText("Synthetic brief request", { exact: true }).waitFor();
  await page.unroute("**/api/composer", rejectSyntheticBrief);
  await page.unroute(graphUrl, delayAcknowledgedRefresh);
  await page.locator('[data-kind="interview"]').first().press("Enter");
  const first = "# Renewal\nRetain logging.\nExtend by seven days.";
  transition(id, 2, "propose", { draft: first });
  await page.getByRole("button", { name: "Approve this draft" }).waitFor();
  const second = await ctx.newPage();
  await second.goto(page.url());
  await second.getByRole("button", { name: "Approve this draft" }).waitFor();
  const secondSnapshot = await (await second.request.get(url + "/api/graph")).json();
  const holdSecondVisit = (route) => route.fulfill({ json: secondSnapshot });
  await second.route(graphUrl, holdSecondVisit);
  await second.getByRole("button", { name: "Request changes", exact: true }).click();
  await second.getByRole("textbox", { name: "Requested changes" }).fill("My unsent feedback");
  await page.getByRole("button", { name: "Request changes", exact: true }).click();
  await page
    .getByRole("textbox", { name: "Requested changes" })
    .fill("Count from the original due date.");
  const changesResponse = page.waitForResponse(response => response.url().endsWith("/request-changes"));
  await composer.getByRole("button", { name: "Send requested changes" }).click();
  assert.equal((await changesResponse).status(), 200);
  await second.getByRole("button", { name: "Approve this draft" }).click();
  await second.unroute(graphUrl, holdSecondVisit);
  await idleBrief.waitFor();
  assert.equal(await idleBrief.inputValue(), "Unsent new brief.");
  await idleBrief.fill("");
  await second.getByText(/conflicts with the recorded visit/).waitFor();
  await second.getByText("This visit ended. Your draft is saved.").waitFor();
  assert.equal(await second.getByRole("textbox", { name: "Requested changes" }).inputValue(), "My unsent feedback");
  transition(id, 4, "propose", {
    draft: first + "\nCount from original due date.",
  });
  await page
    .getByText("+ Count from original due date.", { exact: true })
    .waitFor();
  const approvals = [];
  let releaseApproval;
  const holdApproval = new Promise((resolve) => { releaseApproval = resolve; });
  await page.route("**/approve", async (route) => {
    approvals.push(route.request().postDataJSON());
    if (approvals.length === 1) {
      await holdApproval;
      await route.abort("failed");
    } else await route.continue();
  });
  const firstApproval = page.waitForRequest((request) => request.url().endsWith("/approve"));
  await page.setViewportSize({ width: 360, height: 320 });
  await page.getByRole("button", { name: "Approve this draft" }).click();
  await firstApproval;
  const approving = page.getByRole("button", { name: "Approving…" });
  assert.ok(await approving.isDisabled());
  assert.equal(await approving.getAttribute("aria-busy"), "true");
  await approving.evaluate((button) => { button.click(); button.click(); });
  releaseApproval();
  const awaitingApproval = page.getByRole("button", { name: "Approval awaiting confirmation" });
  await awaitingApproval.waitFor();
  assert.ok(await awaitingApproval.isDisabled());
  assert.equal(approvals.length, 1);
  await retrySubmission(page);
  await page.waitForFunction(() =>
    document.querySelector("#detail").textContent.includes("publishing"),
  );
  await page.locator("#notice").getByText("Submission confirmed.", { exact: true }).waitFor();
  assert.deepEqual(approvals, [approvals[0], approvals[0]]);
  await page.unroute("**/approve");
  await page.setViewportSize(viewport);
  for (
    let i = 0;
    i < 30 &&
    call("telos", "interview", "show", "--id", id).state !== "published";
    i++
  )
    call("step");
  await page
    .getByRole("button", { name: "Open published specification" })
    .click();
  const pinnedSpec = new URL(page.url()).hash;
  const firstRevisions = panel.locator('[data-subject-history="revisions"]');
  await firstRevisions.locator("summary").click();
  await firstRevisions.getByRole("button", { name: "Open change", exact: true }).click();
  const proposalHistory = panel.locator('[data-subject-history="proposals"]');
  await proposalHistory.locator("summary").click();
  await proposalHistory.getByRole("button", { name: /Published as r1/ }).waitFor();
  await proposalHistory.getByRole("button", { name: /Changes requested/ }).click();
  await panel.getByText("Requested changes", { exact: true }).waitFor();
  await panel.getByRole("button", { name: "Open change", exact: true }).click();
  await panel.getByRole("button", { name: "Open published specification", exact: true }).click();
  assert.equal(new URL(page.url()).hash, pinnedSpec);
  await openCanvas(page);
  const publicationFilter = page.getByLabel("Completed", { exact: true });
  const historyFilter = page.getByLabel("Show history", { exact: true });
  assert.equal(await page.locator('.node[data-kind="brief"], .node[data-kind="draft"]').count(), 0);
  await historyFilter.check();
  assert.equal(await page.locator('.node[data-kind="brief"]').count(), 1);
  assert.equal(await page.locator('.node[data-kind="draft"]').count(), 2);
  await publicationFilter.uncheck();
  assert.equal(await page.locator('.node[data-kind="interview"], .node[data-kind="brief"], .node[data-kind="draft"]').count(), 0);
  await publicationFilter.check();
  await historyFilter.uncheck();
  await page.locator("#canvas-menu > summary").press("Escape");
  await page.getByRole("button", { name: "Revise specification" }).click();
  const revisionBrief = composer.getByRole("textbox", { name: "Revision brief" });
  await revisionBrief.fill("Previously saved revision draft.");
  await page.getByRole("button", { name: "Close detail" }).click();
  await composer.getByRole("button", { name: "New brief" }).click();
  await composer.getByRole("textbox", { name: "What do you want to build?" }).fill("Clarify holiday extensions.");
  await openCanvas(page);
  await page.getByRole("button", { name: "Fit", exact: true }).click();
  const specKey = decodeURIComponent(pinnedSpec.slice(1));
  const spec = page.locator(`.node[data-key=${JSON.stringify(specKey)}]`);
  const originalSpec = await spec.boundingBox();
  const dropTarget = await composer.locator("#brief").boundingBox();
  await page.mouse.move(originalSpec.x + originalSpec.width / 2, originalSpec.y + originalSpec.height / 2);
  await page.mouse.down();
  await page.mouse.move(dropTarget.x + dropTarget.width / 2, dropTarget.y + dropTarget.height / 2, { steps: 6 });
  assert.equal(await composer.getAttribute("data-spec-drop"), "active");
  await page.mouse.up();
  assert.equal(await composer.getAttribute("data-spec-drop"), null);
  assert.deepEqual(await spec.boundingBox(), originalSpec);
  assert.equal(new URL(page.url()).hash, "");
  assert.equal(await revisionBrief.inputValue(), "Clarify holiday extensions.");
  assert.ok(await revisionBrief.evaluate((field) => document.activeElement === field));
  await composer.getByRole("button", { name: /^Open specification .* · r1$/ }).press("Enter");
  assert.equal(new URL(page.url()).hash, pinnedSpec);
  await page.locator("#panel").getByText("Revision 1", { exact: true }).waitFor();
  assert.equal(await revisionBrief.inputValue(), "Clarify holiday extensions.");
  await page.reload();
  assert.equal(await revisionBrief.inputValue(), "Clarify holiday extensions.");
  const detach = composer.getByRole("button", { name: "Detach specification" });
  const newBrief = composer.getByRole("textbox", { name: "What do you want to build?" });
  await detach.click();
  assert.equal(await detach.count(), 0);
  assert.equal(await newBrief.inputValue(), "Clarify holiday extensions.");
  assert.ok(await newBrief.evaluate((field) => document.activeElement === field));
  assert.equal(new URL(page.url()).hash, pinnedSpec);
  await page.reload();
  assert.equal(await newBrief.inputValue(), "Clarify holiday extensions.");
  await page.getByRole("button", { name: "Revise specification" }).click();
  assert.equal(await revisionBrief.inputValue(), "Clarify holiday extensions.");
  await composer.getByRole("button", { name: "Submit revision brief" }).click();
  await page.waitForFunction(
    (old) =>
      location.hash.startsWith("#interview") &&
      !decodeURIComponent(location.hash).endsWith(old),
    id,
  );
  const edit = decodeURIComponent(new URL(page.url()).hash.slice(1)).slice(10);
  const revision = call("telos", "interview", "show", "--id", edit);
  assert.equal(revision.brief, "Clarify holiday extensions.");
  const base = revision.base;
  assert.equal(base.body, first + "\nCount from original due date.");
  transition(edit, 0, "propose", {
    draft: base.body + "\nNever extend over holidays.",
  });
  await page
    .getByText("+ Never extend over holidays.", { exact: true })
    .waitFor();
  await page.setViewportSize({ width: 375, height: 740 });
  await page.waitForFunction(() => {
    const panel = document.querySelector("#panel").getBoundingClientRect();
    const composer = document.querySelector("#composer").getBoundingClientRect();
    return panel.bottom < composer.top && Math.abs(composer.left - 16) < 2;
  });
  await panelGrip.press("End");
  const expandedPanel = await panel.boundingBox();
  const topHandle = await panelGrip.boundingBox();
  await page.mouse.move(topHandle.x + topHandle.width / 2, topHandle.y + topHandle.height / 2);
  await page.mouse.down();
  await page.mouse.move(topHandle.x + topHandle.width / 2, topHandle.y + topHandle.height / 2 + 56);
  await page.mouse.up();
  const shorterPanel = await panel.boundingBox();
  assert.ok(Math.abs(shorterPanel.height - expandedPanel.height + 56) < 2);
  assert.ok(Math.abs(shorterPanel.y + shorterPanel.height - (expandedPanel.y + expandedPanel.height)) < 2);
  await page.getByRole("button", { name: "Approve this draft" }).focus();
  await page.keyboard.press("Enter");
  await page.waitForFunction(() =>
    document.querySelector("#detail").textContent.includes("publishing"),
  );
  for (
    let i = 0;
    i < 30 &&
    call("telos", "interview", "show", "--id", edit).state !== "published";
    i++
  )
    call("step");
  await page
    .getByRole("button", { name: "Open published specification" })
    .click();
  const tip = call("telos", "spec", "show", "--id", base.spec_id);
  assert.equal(tip.revision, 2);
  assert.equal(tip.body, base.body + "\nNever extend over holidays.");
  assert.equal(await page.locator('.node[data-kind="spec"]').count(), 1);
  assert.equal(await page.locator('.node[data-kind="draft"], .node[data-kind="brief"]').count(), 0);
  const revisions = panel.locator("details").filter({ has: page.getByText("Revisions · 2", { exact: true }) });
  await revisions.locator("summary").click();
  assert.equal(await revisions.getByRole("button", { name: /Originating brief/ }).count(), 2);
  await revisions.getByLabel("Compare specification revisions").selectOption({ label: "Compare with r1" });
  await revisions.getByText("r1 → r2", { exact: true }).waitFor();
  await revisions.getByRole("button", { name: "Open r1", exact: true }).click();
  await panel.getByText("Revision 1", { exact: true }).waitFor();

  writeFileSync(join(dir, "task"), "Update lending rules");
  writeFileSync(join(dir, "criteria"), "Holiday extension is rejected.");
  const work = call(
    "telos",
    "work",
    "create",
    "--spec-id",
    base.spec_id,
    "--spec-revision",
    "2",
    "--instructions-file",
    "task",
    "--criteria-file",
    "criteria",
  );
  call("telos", "execution", "create", "--id", "activity-1", "--ref", work.ref);
  call(
    "telos",
    "evidence",
    "add",
    "--id",
    "test-report",
    "--execution-id",
    "activity-1",
    "--kind",
    "review",
    "--ref",
    "artifact:review",
  );
  await page.getByRole("button", { name: "Close detail" }).click();
  await page.locator(".node[data-kind=evidence]").waitFor();
  await openCanvas(page);
  await page.getByRole("button", { name: "Fit", exact: true }).click();
  await page.locator(".node[data-kind=evidence]").click();
  const evidenceReference = page.getByText("artifact:review", { exact: true }).first();
  await evidenceReference.waitFor();
  await page.setViewportSize({ width: 1200, height: 800 });
  await openCanvas(page);
  const pendingFilter = page.getByLabel("Pending", { exact: true });
  await pendingFilter.uncheck();
  await page.locator(".node[data-kind=evidence]").waitFor({ state: "hidden" });
  await evidenceReference.waitFor();
  await pendingFilter.check();
  await page.locator(".node[data-kind=evidence]").waitFor();
  await visibility.press("Escape");
  await page.getByRole("button", { name: "Close detail" }).click();
  await openCanvas(page);
  await page.getByRole("button", { name: "Fit", exact: true }).click();
  const task = page.locator(".node[data-kind=work]").first();
  const left = () => task.evaluate((el) => el.style.left);
  const original = await left();
  const box = await task.locator("strong").boundingBox();
  await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2);
  await page.mouse.down();
  await page.mouse.move(box.x + box.width / 2 + 40, box.y + box.height / 2 + 24, { steps: 4 });
  await page.mouse.up();
  assert.equal(await page.evaluate(() => getSelection().toString()), "");
  const moved = await left();
  assert.notEqual(moved, original);
  const taskKey = await task.getAttribute("data-key");
  await page.waitForFunction(({ taskKey, moved }) => {
    const key = Object.keys(localStorage).find((key) => key.endsWith(":layout"));
    return Math.abs(JSON.parse(localStorage.getItem(key)).positions[taskKey]?.x - parseFloat(moved)) < 0.01;
  }, { taskKey, moved });
  await page.reload();
  await task.waitFor();
  assert.equal(await left(), moved);
  await page.evaluate(() => {
    const key = Object.keys(localStorage).find((key) => key.endsWith(":layout"));
    const layout = JSON.parse(localStorage.getItem(key));
    layout.view.x = layout.view.y = -10_000;
    localStorage.setItem(key, JSON.stringify(layout));
  });
  await page.reload();
  await task.waitFor();
  await page.keyboard.press("Tab");
  assert.equal(await visibility.evaluate((summary) => summary === document.activeElement), true);
  await page.keyboard.press("Tab");
  assert.equal(await page.locator("#notices > summary").evaluate((summary) => summary === document.activeElement), true);
  await page.keyboard.press("Tab");
  assert.equal(await page.getByRole("button", { name: "Pause dispatch", exact: true })
    .evaluate((button) => button === document.activeElement), true);
  for (let i = 0; i < 3; i++) {
    await page.keyboard.press("Tab");
    assert.ok(await page.evaluate(() => {
      const node = document.activeElement;
      const box = node.getBoundingClientRect();
      return node.matches(".node") &&
        node.contains(document.elementFromPoint(box.x + box.width / 2, box.y + box.height / 2));
    }));
  }
  const failed = "fixture-failed-interview";
  const reject = join(dir, "at");
  writeFileSync(reject, "#!/bin/sh\nexit 1\n", { mode: 0o700 });
  env.PATH = dir + ":" + process.env.PATH;
  writeFileSync(join(dir, "failed-brief"), "Keep this brief in the archive.");
  call("telos", "interview", "start", "--id", failed, "--title", "Failed interview",
    "--brief-file", "failed-brief");
  for (let i = 0; i < 30; i++) {
    call("step");
    const snapshot = call("telos", "interview", "show", "--id", failed);
    if (snapshot.actions.includes("archive")) break;
    if (i === 29) assert.fail("Failed assessment never became archivable");
    if (snapshot.blocker) await new Promise((resolve) => setTimeout(resolve, 5500));
  }
  const staleArchive = spawnSync(
    cli,
    ["telos", "interview", "archive", "--id", failed, "--expected", "1"],
    { cwd: dir, env: { ...env, SERVITOR_API_ERRORS: "1" } },
  );
  assert.equal(staleArchive.status, 49);
  await page.goto(url + "#interview:" + failed);
  await page.reload();
  await page.setViewportSize({ width: 640, height: 420 });
  const retainedDraft = "Keep typing while retry is queued";
  await page.locator("#brief").fill(retainedDraft);
  const retryUrl = "**/api/workflow/nodes/*/retry";
  let retryRequests = 0;
  let retryReceipt;
  let retryOperation;
  let delayRetryRefresh = false;
  let releaseRetryRefresh;
  const retryRefresh = new Promise((resolve) => { releaseRetryRefresh = resolve; });
  await page.route("**/api/graph", async (route) => {
    if (delayRetryRefresh) await retryRefresh;
    await route.fallback();
  });
  await page.route(retryUrl, async (route) => {
    retryRequests++;
    const operation = route.request().postDataJSON().operation_id;
    const response = await route.fetch();
    assert.equal(response.status(), 200);
    const body = await response.json();
    if (retryRequests === 1) {
      retryOperation = operation;
      retryReceipt = body;
      await route.abort();
    } else {
      assert.equal(operation, retryOperation);
      assert.deepEqual(body, retryReceipt);
      delayRetryRefresh = true;
      await route.fulfill({ response });
    }
  });
  const retry = page.locator("#detail").getByRole("button", { name: "Retry", exact: true });
  await retry.click();
  await page.locator("#notice").getByText("Submission awaiting acknowledgement.").waitFor();
  const banner = page.locator("#notice");
  assert.deepEqual(await banner.evaluate((node) => {
    const style = document.body.style;
    const height = style.getPropertyValue("--composer-height");
    const top = node.getBoundingClientRect().top;
    style.setProperty("--composer-height", "280px");
    const resized = node.getBoundingClientRect().top;
    style.setProperty("--composer-height", height);
    return [top, resized];
  }), [72, 72]);
  await banner.waitFor({ state: "hidden" });
  await openCanvas(page);
  await openNotices(page);
  assert.equal(await page.locator("#canvas-menu").evaluate((disclosure) => disclosure.open), true);
  const recent = page.getByRole("list", { name: "Recent notices" });
  await recent.getByText("Submission awaiting acknowledgement.", { exact: false }).first().waitFor();
  await retrySubmission(page);
  await banner.getByText("Retry queued.", { exact: true }).waitFor();
  assert.equal(await page.getByRole("button", { name: "Retry submission", exact: true }).count(), 0);
  assert.equal(await page.locator("#retry-count").isVisible(), false);
  assert.equal(retryRequests, 2);
  assert.equal(await page.locator("#brief").inputValue(), retainedDraft);
  assert.equal(call("action", "show", retryReceipt.action).data.launch_id, retryReceipt.attempt);
  releaseRetryRefresh();
  await page.unroute("**/api/graph");
  await page.unroute(retryUrl);
  await banner.waitFor({ state: "hidden" });
  await page.reload();
  await openNotices(page);
  await recent.getByText("Retry queued.", { exact: false }).waitFor();
  await recent.getByText("Synthetic brief request", { exact: false }).waitFor();
  await page.keyboard.press("Escape");
  await page.setViewportSize({ width: 1280, height: 720 });
  await page.locator("#brief").fill("");
  for (let i = 0; i < 30; i++) {
    call("step");
    const snapshot = call("telos", "interview", "show", "--id", failed);
    if (snapshot.actions.includes("archive")) break;
    if (i === 29) assert.fail("Retried assessment never became archivable");
    if (snapshot.blocker) await new Promise((resolve) => setTimeout(resolve, 5500));
  }
  await page.reload();
  await page.getByRole("button", { name: "Archive failed interview" }).click();
  const failedNode = page.locator(`[data-key="interview:${failed}"]`);
  await failedNode.waitFor({ state: "hidden" });
  await page.reload();
  await openCanvas(page);
  await activityFilter.check();
  await visibility.press("Escape");
  const graph = call("telos", "graph");
  for (const node of graph.nodes.filter((n) => n.archived)) {
    assert.equal(await page.locator(".node").evaluateAll(
      (nodes, key) => nodes.some((n) => n.dataset.key === key),
      node.key,
    ), false);
  }
  await openCanvas(page);
  await historyFilter.check();
  await failedNode.getByText("Archived", { exact: true }).waitFor();
  await historyFilter.uncheck();
  await page.goto(url + "#interview:" + failed);
  await page.reload();
  await page.getByText("archived · visit 0", { exact: true }).waitFor();
  const archived = call("telos", "interview", "show", "--id", failed, "--history");
  assert.equal(archived.archived, true);
  const replay = call("telos", "interview", "archive", "--id", failed, "--expected", "0");
  assert.equal(replay.state, "archived");
  assert.equal(call("status").actions.some((a) => a.instance === failed), false);
  assert.equal(archived.brief, "Keep this brief in the archive.");
  await page.goto(url + pinnedSpec);
  await page.reload();
  await page.getByRole("button", { name: "Revise specification" }).click();
  assert.equal(await revisionBrief.inputValue(), "");
  await page.getByRole("button", { name: "Restore saved draft" }).click();
  assert.equal(await revisionBrief.inputValue(), "Previously saved revision draft.");
  await revisionBrief.fill("Start an independent follow-up.");
  await detach.click();
  await submitBrief.click();
  await page.waitForFunction(() => decodeURIComponent(location.hash).startsWith("#interview:"));
  const detachedId = decodeURIComponent(new URL(page.url()).hash.slice(1)).slice(10);
  const independent = call("telos", "interview", "show", "--id", detachedId);
  assert.equal(independent.brief, "Start an independent follow-up.");
  assert.equal(independent.base, undefined);
  assert.equal(await newBrief.inputValue(), "");
});

scenario("implementation-receipt-replay", async ({ ctx, dir, env, start }) => {
  const repo = join(dir, "delivery-repo");
  mkdirSync(repo);
  execFileSync("git", ["init", "-q"], { cwd: repo });
  execFileSync("git", [
    "-c", "user.name=Fixture", "-c", "user.email=fixture@example.test",
    "commit", "-qm", "base", "--allow-empty",
  ], { cwd: repo });
  const specFile = join(dir, "delivery-spec");
  writeFileSync(specFile, "Write a greeting.\n");
  const deliverySpec = JSON.parse(execFileSync(cli, [
    "telos", "spec", "publish", "--title", "Greeting", "--body-file", specFile,
  ], { cwd: repo, env, encoding: "utf8" }));
  const deliveryUrl = await start(repo);
  const deliveryPage = await ctx.newPage();
  deliveryPage.setDefaultTimeout(12000);
  const deliveryKey = "telos:spec:" + deliverySpec.id + ":1";
  await deliveryPage.goto(deliveryUrl + "#" + encodeURIComponent(deliveryKey));
  await deliveryPage.route("**/api/implementations", async (route) => {
    const response = await route.fetch();
    assert.equal(response.status(), 200);
    await route.abort("failed");
  }, { times: 1 });
  await deliveryPage.getByRole("button", { name: "Implement this revision" }).click();
  const pendingImplementation = deliveryPage.getByRole("button", {
    name: "Implementation awaiting confirmation",
  });
  await pendingImplementation.waitFor();
  assert.ok(await pendingImplementation.isDisabled());
  await deliveryPage.reload();
  await retrySubmission(deliveryPage);
  await deliveryPage.locator('#nodes [data-kind="workflow"]').getByText("Queued", { exact: true }).waitFor();
  await deliveryPage.locator("#panel").getByRole("heading", { name: "Delivery branch" }).waitFor();
  assert.equal(await deliveryPage.locator('#nodes [data-kind="workflow"]').count(), 1);
  await deliveryPage.close();
});

scenario("planning-recovery-and-workflow-decisions", async ({ ctx, dir, env, start }) => {
  const intentRepo = join(dir, "intent-repo");
  mkdirSync(intentRepo);
  execFileSync("git", ["init", "-q"], { cwd: intentRepo });
  execFileSync("git", [
    "-c", "user.name=Fixture", "-c", "user.email=fixture@example.test",
    "commit", "-qm", "base", "--allow-empty",
  ], { cwd: intentRepo });
  execFileSync("git", ["branch", "delivery"], { cwd: intentRepo });
  mkdirSync(join(intentRepo, ".servitor"));
  writeFileSync(join(intentRepo, ".servitor", "actualization.json"), JSON.stringify({
    mode: "approved-specs", target: "refs/heads/delivery", provider: "codex",
  }));
  const intentCall = (...args) => {
    const text = execFileSync(cli, args, { cwd: intentRepo, env, encoding: "utf8" }).trim();
    return text ? JSON.parse(text.split("\n")[0]) : null;
  };
  const intentUrl = await start(intentRepo);
  const intentPage = await ctx.newPage();
  intentPage.setDefaultTimeout(12000);
  const stopLegacyStarts = await routeLegacyInterviewStarts(intentPage);
  await intentPage.goto(intentUrl);
  await intentPage.getByLabel("What do you want to build?").fill("Show usage on request");
  await intentPage.getByRole("button", { name: "Submit brief", exact: true }).click();
  await intentPage.waitForFunction(() => decodeURIComponent(location.hash).startsWith("#interview:"));
  const intentId = decodeURIComponent(new URL(intentPage.url()).hash.slice(1)).slice(10);
  const criteriaFile = join(dir, "delivery-proposal.json");
  writeFileSync(criteriaFile, JSON.stringify({
    draft: "Add help output.",
    obligations: JSON.stringify({ version: 1, obligations: [
      { id: "usage", scope: "CLI", criterion: "Print usage when requested." },
    ] }),
  }));
  intentCall("workflow", "transition", "apply", "--id", intentId, "--expected", "0",
    "--name", "propose", "--operation-id", "mock-proposal", "--refs-file", criteriaFile);
  await intentPage.reload();
  await intentPage.getByText("Delivery target · refs/heads/delivery", { exact: true }).waitFor();
  await intentPage.getByText("CLI · Print usage when requested.", { exact: true }).waitFor();
  await intentPage.getByRole("button", { name: "Approve this draft" }).click();
  await intentPage.getByText("publishing · visit 2", { exact: true }).waitFor();
  for (let i = 0; i < 12; i++) {
    if (intentCall("telos", "interview", "show", "--id", intentId).state === "published") break;
    intentCall("step");
  }
  await intentPage.reload();
  await intentPage.getByText("Queued for planning · refs/heads/delivery", { exact: true }).waitFor();
  await intentPage.getByRole("button", { name: "Open published specification" }).click();
  await intentPage.getByText("CLI · Print usage when requested.", { exact: true }).waitFor();
  assert.equal(await intentPage.getByRole("button", { name: "Implement this revision" }).count(), 0);

  const planning = intentCall("step");
  assert.equal(planning.event, "planning_requested");
  intentCall("workflow", "transition", "apply", "--id", planning.instance, "--expected", "0",
    "--name", "execution_failed", "--operation-id", "failed-plan",
    "--ref", "failure=Invalid structured provider result");
  const failedPlanningUrl = intentUrl + "#" + encodeURIComponent("workflow:" + planning.instance);
  const planningCount = () => intentCall("telos", "graph").nodes
    .filter((node) => node.kind === "workflow" && node.delivery_role === "batch").length;
  await intentPage.setViewportSize({ width: 390, height: 520 });
  await intentPage.reload();
  await intentPage.getByRole("button", { name: "Open delivery workflow" }).click();
  await intentPage.getByText("Invalid structured provider result", { exact: true }).waitFor();
  const retryPlanning = intentPage.getByRole("button", { name: "Retry planning", exact: true });

  const policyFile = join(intentRepo, ".servitor", "actualization.json");
  const policy = readFileSync(policyFile, "utf8");
  writeFileSync(policyFile, JSON.stringify({ ...JSON.parse(policy), target: "refs/heads/other" }));
  await retryPlanning.click();
  await intentPage.locator("#notice").getByText("Project no longer authorizes this delivery", { exact: true }).waitFor();
  assert.equal(planningCount(), 1);
  writeFileSync(policyFile, policy);

  let replacement;
  await intentPage.route("**/api/actualizations/*/retry", async (route) => {
    const response = await route.fetch();
    assert.equal(response.status(), 200);
    replacement = (await response.json()).instance;
    await route.abort("failed");
  }, { times: 1 });
  await retryPlanning.click();
  const pendingPlanning = intentPage.getByRole("button", { name: "Planning retry awaiting confirmation" });
  await pendingPlanning.waitFor();
  assert.ok(await pendingPlanning.isDisabled());
  assert.equal(planningCount(), 2);
  await intentPage.reload();
  await retrySubmission(intentPage);
  await intentPage.waitForFunction(
    (id) => decodeURIComponent(location.hash) === "#workflow:" + id, replacement,
  );
  assert.equal(planningCount(), 2);
  assert.ok(intentCall("telos", "graph").edges.some((edge) =>
    edge.from === "workflow:" + planning.instance &&
    edge.to === "workflow:" + replacement && edge.relation === "retried as"));
  await intentPage.goto(failedPlanningUrl);
  await intentPage.reload();
  await intentPage.getByText("Invalid structured provider result", { exact: true }).waitFor();
  await intentPage.getByRole("button", { name: "Open planning retry" }).click();
  await intentPage.waitForFunction(
    (id) => decodeURIComponent(location.hash) === "#workflow:" + id, replacement,
  );
  mkdirSync(join(intentRepo, ".servitor", "workflows"));
  writeFileSync(join(intentRepo, ".servitor", "workflows.json"), JSON.stringify({
    version: 1, entry_points: { brief: "operator-check" },
    workflows: { "operator-check": ".servitor/workflows/operator-check.json" },
  }));
  writeFileSync(join(intentRepo, ".servitor", "workflows", "operator-check.json"), JSON.stringify({
    version: 1, id: "operator-check",
    definition: {
      initial: "review", states: ["review", "done"], terminal: ["done"],
      transitions: [{ name: "respond", from: "review", to: "done", requires: ["answer"] }],
    },
    policy: { states: { review: { decision: {
      prompt: "What should the validator check?",
      choices: [{ id: "answer", label: "Send check", edge: "respond", text: "required", text_ref: "answer" }],
    } } } },
  }));
  await stopLegacyStarts();
  await intentPage.reload();
  await intentPage.getByLabel("What do you want to build?").fill("Operator check fixture");
  await intentPage.getByRole("button", { name: "Submit brief", exact: true }).click();
  await intentPage.getByRole("heading", { name: "Operator check fixture" }).waitFor();
  const checkId = decodeURIComponent(new URL(intentPage.url()).hash.slice(1)).slice("workflow:".length);
  intentCall("pause");
  for (let i = 0; i < 16; i++) {
    if (intentCall("workflow", "decision", "list", "--id", checkId, "--open")) break;
    intentCall("step");
  }
  assert.equal(intentCall("workflow", "decision", "list", "--id", checkId, "--open").status, "open");
  await intentPage.reload();
  await intentPage.locator('#nodes [data-decision]').getByText("Waiting for you", { exact: true }).waitFor();
  const attachDecision = intentPage.getByRole("button", { name: "Attach decision", exact: true });
  await intentPage.locator("#brief").fill("Retain this unrelated brief.");
  const needsYou = intentPage.getByRole("button", { name: "Needs you · 1", exact: true });
  await needsYou.press("Enter");
  await intentPage.locator("#decision-activity").getByRole("button", { name: /What should the validator check/ }).press("Enter");
  const response = intentPage.getByLabel("What should the validator check?");
  assert.equal(await response.inputValue(), "Retain this unrelated brief.");
  await response.fill("Check the exit status.");
  await intentPage.getByRole("button", { name: "Detach decision" }).click();
  assert.equal(await intentPage.getByLabel("What do you want to build?").inputValue(), "Check the exit status.");
  await intentPage.getByRole("button", { name: "Restore saved draft" }).click();
  assert.equal(await intentPage.getByLabel("What do you want to build?").inputValue(), "Retain this unrelated brief.");
  await intentPage.getByLabel("What do you want to build?").fill("");
  await attachDecision.click();
  assert.equal(await response.inputValue(), "Check the exit status.");
  await intentPage.route("**/api/decisions/*/response", async (route) => {
    const receipt = await route.fetch();
    assert.equal(receipt.status(), 200);
    await route.abort("failed");
  }, { times: 1 });
  await intentPage.locator("#composer-send").click();
  await intentPage.locator("#retry-count").waitFor();
  await intentPage.reload();
  await retrySubmission(intentPage);
  await intentPage.locator("#panel").getByRole("heading", { name: "Waiting for you" }).waitFor({ state: "hidden" });
  assert.equal(intentCall("workflow", "transition", "history", "--id", checkId).refs.answer, "Check the exit status.");
  const savedBrief = intentPage.getByLabel("What do you want to build?");
  await savedBrief.waitFor();
  assert.equal(await savedBrief.inputValue(), "");
  await intentPage.getByRole("button", { name: "Restore saved draft" }).click();
  assert.equal(await savedBrief.inputValue(), "Check the exit status.");
  await intentPage.close();
});

scenario("canvas-pause-and-resume", async ({ ctx, dir, env, start }) => {
  const page = await ctx.newPage();
  const url = await start();
  const call = (...args) => JSON.parse(execFileSync(cli, args, { cwd: dir, env, encoding: "utf8" }));
  await page.setViewportSize({ width: 390, height: 520 });
  await page.goto(url);
  const pause = page.getByRole("button", { name: "Pause dispatch", exact: true });
  const resume = page.getByRole("button", { name: "Resume dispatch", exact: true });
  const status = page.locator("#dispatch-status");
  await pause.click();
  await resume.waitFor();
  assert.equal(await status.textContent(), "Paused");
  assert.equal(call("status").paused, 1);

  await resume.click();
  await pause.waitFor();
  assert.equal(call("status").paused, 0);
  await status.waitFor({ state: "hidden" });

  call("pause");
  await resume.waitFor();
  assert.equal(await status.textContent(), "Paused");
  const { project } = await (await page.request.get(url + "/api/graph")).json();
  const headers = { Origin: url, "X-Servitor-Project": project };
  const rejected = await page.request.post(url + "/api/controller", {
    headers: { ...headers, Origin: "http://localhost:1" }, data: { paused: false },
  });
  assert.equal(rejected.status(), 403);

  const db = join(env.XDG_STATE_HOME, "servitor", "servitor.sqlite3");
  execFileSync("sqlite3", [db, "INSERT INTO controller_drain SELECT project, 'requested' FROM control;"], { env });
  await page.getByText("Draining…", { exact: true }).waitFor();
  assert.equal(await resume.isDisabled(), true);
  const staleResume = await page.request.post(url + "/api/controller", { headers, data: { paused: false } });
  assert.equal(staleResume.status(), 409);
  assert.equal(call("status").draining, 1);

  call("resume");
  await pause.waitFor();
  assert.equal(call("status").paused, 0);
  await page.close();
});

scenario("composer-workflow-triggers-and-draft-routing", async ({ ctx, dir, env, start }) => {
  const bundled = JSON.parse(readFileSync(new URL("../../workflows/telos-interview.json", import.meta.url), "utf8"));
  for (const renamed of [false, true]) {
    const cwd = join(dir, renamed ? "copied" : "default");
    mkdirSync(cwd);
    const call = (...args) => execFileSync(cli, args, { cwd, env, encoding: "utf8" }).trim()
      .split("\n").filter(Boolean).map(line => JSON.parse(line));
    if (renamed) {
      execFileSync("git", ["init", "-q"], { cwd });
      execFileSync("git", ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.test",
        "commit", "-qm", "base", "--allow-empty"], { cwd });
      execFileSync("git", ["branch", "delivery"], { cwd });
      mkdirSync(join(cwd, ".servitor"));
      writeFileSync(join(cwd, ".servitor", "actualization.json"), JSON.stringify({
        mode: "approved-specs", target: "refs/heads/delivery", provider: "copilot",
      }));
      const copy = { ...bundled, id: "design-interview", triggers: [{ ...bundled.triggers[0], label: "Design interview" }] };
      const plain = { ...bundled, id: "plain-intake", triggers: [{ ...bundled.triggers[0], label: "Plain intake", prompt: "Describe the task", attachments: [], inputs: { brief: "text", title: "title" } }] };
      writeFileSync(join(cwd, ".servitor", "copy.json"), JSON.stringify(copy));
      writeFileSync(join(cwd, ".servitor", "plain.json"), JSON.stringify(plain));
      writeFileSync(join(cwd, ".servitor", "workflows.json"), JSON.stringify({
        version: 1, entry_points: { composer: { selection: "design", trigger: "intake" } },
        workflows: { design: ".servitor/copy.json", plain: ".servitor/plain.json" },
      }));
    }
    writeFileSync(join(cwd, "spec.md"), "Exact pinned body.\n");
    const [spec] = call("telos", "spec", "publish", "--title", "Existing design", "--body-file", "spec.md");
    const url = await start(cwd);
    const page = await ctx.newPage();
    await page.setViewportSize({ width: 650, height: 460 });
    await page.goto(url);
    const picker = page.getByRole("combobox", { name: "Workflow", exact: true });
    const selection = renamed ? "design" : "builtin:interview";
    const label = renamed ? "Design interview" : "Interview";
    await picker.waitFor();
    assert.equal(await picker.locator("option:checked").textContent(), label);
    const field = page.locator("#brief");
    assert.equal(await field.getAttribute("aria-label"), "What do you want to build?");
    assert.equal(await field.getAttribute("placeholder"), "What do you want to build?");
    assert.equal(await page.locator("#composer").getByText("What do you want to build?", { exact: true }).count(), 0);
    const original = "  Rework the café view.\nKeep the toolbar.  ";
    await field.fill(original);
    if (renamed) {
      await picker.selectOption({ label: "Plain intake" });
      assert.equal(await page.getByRole("textbox", { name: "Describe the task" }).getAttribute("placeholder"), "Describe the task");
    }
    assert.equal(await field.inputValue(), original);
    await page.locator(`.node[data-key="telos:spec:${spec.id}:1"]`).press("Enter");
    const attach = page.getByRole("button", { name: "Revise specification", exact: true });
    const detach = page.getByRole("button", { name: "Detach specification", exact: true });
    await attach.press("Enter");
    assert.equal(await field.inputValue(), original);
    if (renamed) {
      assert.equal(await page.locator("#composer-send").isDisabled(), true);
      await picker.selectOption({ label });
    }
    const edited = original + "\n  And preserve this edit.  ";
    await field.fill(edited);
    await detach.press("Enter");
    assert.equal(await field.inputValue(), edited);
    await attach.press("Enter");
    assert.equal(await field.inputValue(), edited);
    await page.reload();
    await detach.waitFor();
    assert.equal(await field.inputValue(), edited);
    const loseReceipt = async (route) => {
      if (route.request().method() !== "POST") return route.fallback();
      const response = await route.fetch();
      if (!response.ok()) return route.fulfill({ response });
      await route.abort("failed");
    };
    await page.route("**/api/composer", loseReceipt);
    const [post] = await Promise.all([
      page.waitForRequest((request) => request.method() === "POST" && request.url() === url + "/api/composer"),
      page.locator("#composer-send").click(),
    ]);
    const payload = post.postDataJSON();
    assert.equal(payload.text, edited);
    assert.equal(payload.selection, selection);
    assert.equal(payload.spec, `telos:spec:${spec.id}:1`);
    await page.locator("#notice").getByText("Submission awaiting acknowledgement.", { exact: false }).waitFor();
    assert.equal(call("workflow", "instance", "list").length, 0);
    const graph = await (await page.request.get(url + "/api/graph")).json();
    const headers = { Origin: url, "X-Servitor-Project": graph.project };
    if (renamed) {
      writeFileSync(join(cwd, ".servitor", "workflows.json"), '{"version":1}');
      const stale = await page.request.post(url + "/api/composer", {
        headers, data: { ...payload, operation_id: "stale-start" },
      });
      assert.equal(stale.status(), 409);
      assert.equal(await field.inputValue(), edited);
    }
    await page.unroute("**/api/composer", loseReceipt);
    await retrySubmission(page);
    await page.locator("#notice").getByText("Submission queued.", { exact: true }).waitFor();
    await page.waitForFunction(() => location.hash.startsWith("#workflow"));
    await page.getByText("Waiting for the controller to start this workflow.", { exact: true }).waitFor();
    assert.equal(call("step")[0].event, "composer_started");
    const instances = call("workflow", "instance", "list");
    assert.equal(instances.length, 1);
    const [instance] = call("workflow", "instance", "show", "--id", instances[0].id);
    assert.match(instance.definition, renamed ? /^design-interview-/ : /^telos-interview-/);
    assert.equal(instance.refs.brief, edited);
    assert.equal(Number(instance.refs.base_revision), 1);
    assert.equal(instance.refs.base_body, "Exact pinned body.\n");
    if (renamed) assert.equal(instance.refs.interpreter_provider, "copilot");
    const changed = await page.request.post(url + "/api/composer", {
      headers, data: { ...payload, text: "A different draft" },
    });
    assert.equal(changed.status(), 409);
    const proposal = "# Revised design\nKeep the toolbar.";
    const refs = join(cwd, "proposal.json");
    writeFileSync(refs, JSON.stringify({ draft: proposal, obligations: JSON.stringify({ version: 1, obligations: [
      { id: "toolbar", scope: "Canvas", criterion: "Keep the toolbar." },
    ] }) }));
    call("workflow", "transition", "apply", "--id", instance.id, "--expected", "0", "--name", "propose",
      "--operation-id", "proposal-fixture", "--refs-file", refs);
    assert.equal(call("step")[0].event, "decision_requested");
    await page.reload();
    if (renamed) await page.getByText("Delivery target · refs/heads/delivery", { exact: true }).waitFor();
    await page.getByRole("button", { name: "Approve this draft", exact: true }).click();
    await page.getByRole("button", { name: "Approve this draft", exact: true }).waitFor({ state: "hidden" });
    for (let i = 0; i < 15; i++) {
      if (call("workflow", "instance", "show", "--id", instance.id)[0].state === "published") break;
      const step = call("step")[0];
      assert.notEqual(step.event, "blocked", JSON.stringify(step));
    }
    assert.equal(call("workflow", "instance", "show", "--id", instance.id)[0].state, "published");
    const briefCard = page.locator(`.node[data-key="brief:${instance.id}"]`);
    await briefCard.waitFor({ state: "hidden" });
    await openCanvas(page);
    await page.getByRole("checkbox", { name: "Show history", exact: true }).check();
    await briefCard.getByText("completed", { exact: true }).waitFor();
    assert.equal(call("telos", "spec", "show", "--id", spec.id)[0].revision, 2);
    const event = call("telos", "event", "list").at(-1);
    assert.equal(event.instance, instance.id);
    assert.ok(event.approval);
    if (renamed) {
      assert.ok(event.admission);
      assert.ok(event.criteria);
      const [planning] = call("step");
      assert.equal(planning.event, "planning_requested");
      assert.ok(call("project", "subscriptions").some(receipt => receipt.state === "started" && receipt.instance === planning.instance));
      assert.equal(call("workflow", "instance", "show", "--id", planning.instance)[0].refs.spec, event.subject);
    }
    await page.close();
  }
});

scenario("live-execution-during-delayed-refresh", async ({ ctx, start: startFixture }) => {
  const url = await startFixture();
  const executionPage = await ctx.newPage();
  await executionPage.setViewportSize({ width: 640, height: 420 });
  const parallelDeliveryKey = "workflow:parallel-delivery";
  const run = "00000000-0000-0000-0000-000000000001";
  const attempt = "00000000-0000-0000-0000-000000000002";
  const start = Math.floor(Date.now() / 1000) - 60;
  const parallel = Array.from({ length: 10 }, (_, i) => ({
    key: "workflow:track-" + i, kind: "workflow", title: "Track " + i,
    started_at: start, stage_started_at: start, state: "testing",
  }));
  let holdGraph = false, releaseGraph, emit = false;
  await executionPage.route("**/api/graph", async (route) => {
    if (holdGraph) {
      holdGraph = false;
      await new Promise((resolve) => { releaseGraph = resolve; });
    }
    return route.fulfill({ json: {
      project: "execution-ui-fixture",
      nodes: [{ key: parallelDeliveryKey, kind: "workflow", title: "Parallel delivery", state: "executing",
        delivery_role: "parent", started_at: start, stage_started_at: start },
        ...parallel, { key: "run:" + run, id: run, kind: "run", title: "codex", state: "provider" }],
      edges: [...parallel.map(({ key }) => ({ from: parallelDeliveryKey, to: key, relation: "planned" })),
        { from: parallel[0].key, to: "run:" + run, relation: "scheduled" }],
    } });
  });
  await executionPage.route("**/api/nodes/*", (route) => route.fulfill({ json: { state: "testing" } }));
  await executionPage.route("**/api/runs/*/progress?*", (route) => {
    const sent = new URL(route.request().url()).searchParams.get("after") === "1";
    const providerAttempt = { attempt_id: attempt, provider: "codex", started_at: start };
    return route.fulfill({ json: {
      attempt: providerAttempt, attempts: [providerAttempt], cursor: emit ? 1 : 0,
      events: emit && !sent ? [{ at: start, text: "<em>One progress event</em>" }] : [],
      more: false, gap: false,
    } });
  });
  await executionPage.goto(url + "#" + encodeURIComponent(parallelDeliveryKey));
  const inspector = executionPage.locator("#execution");
  await inspector.getByRole("button", { name: "Track 9 · testing" }).waitFor();
  assert.equal(await inspector.getByRole("button").count(), 10);
  await inspector.getByRole("button", { name: "Track 0 · testing" }).press("Enter");
  await inspector.getByText("codex · No output received yet").waitFor();
  await inspector.getByText(/Stage.*Attempt.*Delivery/).waitFor();
  await executionPage.locator("#brief").fill("Brief while tracks are running");
  holdGraph = true;
  await executionPage.evaluate(() => {
    window.fixtureEdge = document.querySelector("#edges path");
    window.dispatchEvent(new Event("focus"));
  });
  const readDeadline = Date.now() + 4000;
  while (!releaseGraph && Date.now() < readDeadline)
    await new Promise((resolve) => setTimeout(resolve, 20));
  assert.ok(releaseGraph);
  emit = true;
  await inspector.getByText(/One progress event/).waitFor();
  const graphRefreshed = executionPage.waitForResponse("**/api/graph");
  releaseGraph();
  await graphRefreshed;
  await executionPage.evaluate(() => new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve))));
  assert.equal(await inspector.locator("pre em").count(), 0);
  assert.equal(await executionPage.evaluate(() =>
    window.fixtureEdge?.isConnected && document.activeElement?.id === "brief"), true);
  assert.equal(await executionPage.locator("#brief").inputValue(), "Brief while tracks are running");
  await executionPage.close();
});

scenario("prerequisites-and-canvas-controls", async ({ ctx, start }) => {
  const url = await start();
  const prerequisitePage = await ctx.newPage();
  await prerequisitePage.setViewportSize({ width: 390, height: 520 });
  prerequisitePage.setDefaultTimeout(12000);
  const review = "workflow:fixture-release";
  const azure = "workflow:fixture-azure";
  const safety = "workflow:fixture-safety";
  const batch = "workflow:fixture-batch";
  const publish = "workflow:fixture-publish";
  let azureState = "failed", showAcceptance = false, linkSafety = false, showAudit = false;
  await prerequisitePage.route("**/api/graph", (route) => route.fulfill({ json: {
    project: "prerequisite-ui-fixture",
    nodes: [
      { key: batch, kind: "workflow", title: "Delivery batch", state: "executing" },
      { key: azure, kind: "workflow", title: "azure-cutover", state: azureState },
      { key: safety, kind: "workflow", title: "refresh-safety", state: "done" },
      { key: review, kind: "workflow", title: "release-evidence",
        ...(azureState === "failed" ? {
          state: "blocked", blocked_by: { key: azure, title: "azure-cutover" },
          wait: { kind: "blocked", blockers: [{ key: azure, title: "azure-cutover" }] },
        } : { state: "waiting" }) },
      { key: publish, kind: "workflow", title: "publish", state: "done" },
      { key: "activity:fixture-release", kind: "activity", title: "reviewing", state: "applied" },
      ...(showAudit ? [{ key: "workflow:audit", kind: "workflow", title: "Audit", state: "waiting" }] : []),
    ],
    edges: [
      { from: batch, to: azure, relation: "planned" },
      { from: azure, to: review, relation: "prerequisite" },
      { from: safety, to: review, relation: "prerequisite" },
      { from: batch, to: review, relation: "planned" },
      { from: review, to: publish, relation: "prerequisite" },
      { from: azure, to: publish, relation: "prerequisite" },
      { from: review, to: "activity:fixture-release", relation: "dispatch" },
      ...(showAcceptance ? [{ from: publish, to: batch, relation: "supports acceptance" }] : []),
      ...(linkSafety ? [{ from: batch, to: safety, relation: "prerequisite" }] : []),
      ...(showAudit ? [{ from: publish, to: "workflow:audit", relation: "prerequisite" }] : []),
    ],
  } }));
  await prerequisitePage.route("**/api/nodes/*", (route) => route.fulfill({ json: { state: "waiting" } }));
  await prerequisitePage.goto(url + "#" + encodeURIComponent(review));
  const prereqs = prerequisitePage.locator('[data-connection-drawer="prerequisite"]');
  await prereqs.getByText("Prerequisites · 2", { exact: true }).waitFor();
  await prerequisitePage.getByRole("button", { name: "Blocked by azure-cutover", exact: true }).waitFor();
  await prerequisitePage.setViewportSize({ width: 1280, height: 720 });
  await openCanvas(prerequisitePage);
  const bounds = await prerequisitePage.locator("#canvas-menu .menu-content").boundingBox();
  const desktopComposer = await prerequisitePage.locator("#composer").boundingBox();
  const zoom = await prerequisitePage.getByRole("navigation", { name: "Canvas zoom" }).boundingBox();
  assert.ok(bounds.y + bounds.height <= desktopComposer.y);
  assert.ok(zoom.y + zoom.height <= desktopComposer.y || zoom.x + zoom.width <= desktopComposer.x);
  await prerequisitePage.waitForFunction(() => {
    const bottom = document.querySelector("#canvas-tools").getBoundingClientRect().bottom;
    const canvasTop = document.querySelector("#canvas").getBoundingClientRect().top;
    const detailTop = document.querySelector("#panel").getBoundingClientRect().top;
    return canvasTop >= bottom && canvasTop - bottom <= 1 && detailTop >= bottom;
  });
  const canvasDisclosure = prerequisitePage.locator("#canvas-menu");
  const isExpanded = () => canvasDisclosure.evaluate((disclosure) => disclosure.open);
  await prerequisitePage.getByRole("button", { name: "Zoom in", exact: true }).click();
  assert.equal(await isExpanded(), true);
  await prerequisitePage.getByRole("button", { name: "Fit", exact: true }).click();
  assert.equal(await isExpanded(), true);
  await prereqs.getByRole("button", { name: "azure-cutover Failed" }).press("Enter");
  await prerequisitePage.getByRole("heading", { name: "azure-cutover", exact: true }).waitFor();
  assert.equal(await isExpanded(), true);
  await canvasDisclosure.locator("summary").press("Escape");
  assert.equal(await isExpanded(), false);
  await prerequisitePage.goto(url + "#" + encodeURIComponent(review));
  await prerequisitePage.reload();
  await prereqs.getByText("Prerequisites · 2", { exact: true }).waitFor();
  await prerequisitePage.setViewportSize({ width: 390, height: 520 });
  assert.equal(await prereqs.evaluate((drawer) => drawer.open), true);
  await prereqs.getByRole("button", { name: "azure-cutover Failed" }).waitFor();
  await prereqs.getByRole("button", { name: "refresh-safety Done" }).waitFor();
  const dependents = prerequisitePage.locator('[data-connection-drawer="dependent"]');
  assert.equal(await dependents.evaluate((drawer) => drawer.open), false);
  await dependents.getByText("Dependents · 1", { exact: true }).click();
  await dependents.getByRole("button", { name: "publish Done" }).waitFor();
  assert.equal(await prereqs.getByText("publish", { exact: true }).count(), 0);
  const context = prerequisitePage.locator('[data-connection-drawer="context"]');
  assert.equal(await context.evaluate((node) => node.open), false);
  assert.equal(await context.getByRole("button", { name: /Delivery batch/ }).count(), 0);
  const highlightedEdges = prerequisitePage.locator('#edges path[data-emphasis="prerequisite"]');
  const dependentEdges = prerequisitePage.locator('#edges path[data-emphasis="dependent"]');
  const contextEdges = prerequisitePage.locator('#edges path[data-emphasis="context"]');
  const dimmedEdges = prerequisitePage.locator('#edges path:not([data-emphasis])');
  assert.deepEqual(await highlightedEdges.allTextContents(), ["prerequisite", "prerequisite"]);
  assert.deepEqual(await dependentEdges.allTextContents(), ["prerequisite"]);
  assert.deepEqual(await contextEdges.allTextContents(), ["planned"]);
  assert.deepEqual(await dimmedEdges.allTextContents(), ["planned"]);
  assert.equal(await dimmedEdges.first().evaluate((edge) => getComputedStyle(edge).opacity), "0.22");
  assert.notEqual(await highlightedEdges.first().evaluate((edge) => getComputedStyle(edge).stroke),
    await dependentEdges.first().evaluate((edge) => getComputedStyle(edge).stroke));
  assert.notEqual(await dependentEdges.first().evaluate((edge) => getComputedStyle(edge).strokeDasharray), "none");

  await context.getByText("Context", { exact: true }).click();
  await context.getByRole("button", { name: /Delivery batch/ }).waitFor();
  assert.equal(await context.getByText("reviewing", { exact: false }).count(), 0);
  const dispatchHistory = prerequisitePage.locator('[data-connection-drawer="dispatch"]');
  const dispatchSummary = dispatchHistory.getByText("Dispatch history · 1", { exact: true });
  await dispatchSummary.waitFor();
  assert.equal(await dispatchHistory.evaluate((drawer) => drawer.open), false);
  await dispatchSummary.click();
  await dispatchHistory.getByRole("button", { name: "reviewing", exact: true }).waitFor();
  azureState = "done";
  await prereqs.getByRole("button", { name: "azure-cutover Done" }).waitFor();
  assert.equal(await context.evaluate((node) => node.open), true);
  assert.equal(await dependents.evaluate((drawer) => drawer.open), true);
  assert.equal(await dispatchHistory.evaluate((drawer) => drawer.open), true);
  await prereqs.getByRole("button", { name: "azure-cutover Done" }).press("Enter");
  await prerequisitePage.getByRole("heading", { name: "azure-cutover", exact: true }).waitFor();
  assert.equal(await highlightedEdges.count(), 0);
  assert.equal(await dependentEdges.count(), 1);
  assert.equal(await contextEdges.count(), 1);
  await dependents.getByText("Dependents · 2", { exact: true }).click();
  await dependents.getByRole("button", { name: "release-evidence Waiting" }).waitFor();
  await dependents.getByRole("button", { name: "publish Done" }).waitFor();
  await openCanvas(prerequisitePage);
  const pendingTrackFilter = prerequisitePage.getByLabel("Pending", { exact: true });
  await pendingTrackFilter.uncheck();
  assert.equal(await prerequisitePage.locator('.node[data-key="workflow:fixture-release"]').count(), 0);
  assert.equal(await prerequisitePage.locator('.node[data-key="workflow:fixture-publish"]').count(), 1);
  assert.equal(await dependentEdges.count(), 1);
  assert.equal(await dependentEdges.locator("title").textContent(), "prerequisite");
  const projectedPrerequisite = prerequisitePage.locator('#edges path[data-projected] title');
  assert.deepEqual(await projectedPrerequisite.allTextContents(), ["prerequisite (via hidden nodes)"]);
  await pendingTrackFilter.check();
  assert.equal(await projectedPrerequisite.count(), 0);
  await prerequisitePage.locator("#canvas-menu > summary").press("Escape");
  assert.equal(await dimmedEdges.count(), 3);
  assert.equal(await context.evaluate((node) => node.open), false);
  await prerequisitePage.getByRole("button", { name: "Close detail", exact: true }).click();
  assert.equal(await dimmedEdges.count(), 5);
  assert.equal(await prerequisitePage.locator("#edges path[data-emphasis]").count(), 0);
  const layoutKey = "telos:prerequisite-ui-fixture:layout";
  await prerequisitePage.evaluate(({ key, review, azure }) => {
    const saved = JSON.parse(localStorage.getItem(key));
    saved.positions[review] = { x: -600, y: 120 };
    saved.positions[azure] = { x: 900, y: -160 };
    localStorage.setItem(key, JSON.stringify(saved));
  }, { key: layoutKey, review, azure });
  showAcceptance = true;
  await prerequisitePage.reload();
  const layout = () => prerequisitePage.evaluate((key) => JSON.parse(localStorage.getItem(key)).positions, layoutKey);
  const autoLayout = prerequisitePage.getByRole("button", { name: "Auto-layout", exact: true });
  await openCanvas(prerequisitePage);
  await autoLayout.waitFor();
  assert.deepEqual((await layout())[review], { x: -600, y: 120 });
  const arrange = prerequisitePage.getByRole("button", { name: "Arrange now", exact: true });
  await arrange.press("Enter");
  const arranged = await layout();
  for (const [from, to] of [[batch, azure], [azure, review], [safety, review], [review, publish]])
    assert.ok(arranged[to].x - arranged[from].x >= 208);
  assert.equal(new Set(Object.values(arranged).map(({ x, y }) => x + ":" + y)).size, 5);
  assert.equal(await autoLayout.getAttribute("aria-pressed"), "true");
  await autoLayout.click();
  assert.equal(await autoLayout.getAttribute("aria-pressed"), "false");
  await prerequisitePage.reload();
  await openCanvas(prerequisitePage);
  await autoLayout.waitFor();
  assert.equal(await autoLayout.getAttribute("aria-pressed"), "false");
  assert.deepEqual(await layout(), arranged);
  linkSafety = true;
  await prerequisitePage.waitForFunction(() => document.querySelectorAll("#edges path").length === 7);
  assert.deepEqual(await layout(), arranged);
  await arrange.click();
  const linked = await layout();
  assert.ok(linked[safety].x - linked[batch].x >= 208);
  assert.equal(await autoLayout.getAttribute("aria-pressed"), "false");
  await autoLayout.click();
  linkSafety = false;
  await prerequisitePage.waitForFunction(({ key, safety, x }) =>
    JSON.parse(localStorage.getItem(key)).positions[safety].x === x,
    { key: layoutKey, safety, x: arranged[safety].x });
  showAudit = true;
  await prerequisitePage.waitForFunction(({ key, publish }) => {
    const { positions } = JSON.parse(localStorage.getItem(key));
    return positions["workflow:audit"]?.x - positions[publish].x >= 208 &&
      positions["workflow:audit"].y >= 0;
  }, { key: layoutKey, publish });
  const colors = await prerequisitePage.evaluate(() => {
    const fixture = document.createElement("div");
    fixture.hidden = true;
    document.body.append(fixture);
    const kinds = ["brief", "interview", "draft", "spec", "work", "workflow",
      "activity", "execution", "run", "evidence", "publication", "subscription"];
    const colors = kinds.map((kind) => {
      const node = document.createElement("button");
      node.className = "node";
      node.dataset.kind = kind;
      fixture.append(node);
      return getComputedStyle(node).backgroundColor;
    });
    fixture.remove();
    return colors;
  });
  assert.equal(new Set(colors).size, colors.length);
  await prerequisitePage.close();
});

scenario("selected-downstream-visibility", async ({ ctx, start }) => {
  const page = await ctx.newPage();
  const root = "workflow:root", child = "workflow:child", grandchild = "workflow:grandchild";
  const unrelated = "workflow:unrelated", rootDispatch = "activity:root", childDispatch = "activity:child";
  const rootRun = "run:root", priorRun = "run:prior", unrelatedDispatch = "activity:unrelated";
  const node = (key) => page.locator(`.node[data-key="${key}"]`);
  await page.route("**/api/graph", (route) => route.fulfill({ json: {
    project: "downstream-visibility-fixture",
    nodes: [
      { key: "work:other-parent", kind: "work", title: "Other parent", state: "done", historical: true },
      { key: root, kind: "workflow", title: "Root", state: "done" },
      { key: child, kind: "workflow", title: "Child", state: "waiting" },
      { key: grandchild, kind: "workflow", title: "Grandchild", state: "waiting" },
      { key: unrelated, kind: "workflow", title: "Unrelated", state: "waiting" },
      { key: rootDispatch, kind: "activity", title: "Root dispatch", state: "applied" },
      { key: childDispatch, kind: "activity", title: "Child dispatch", state: "applied" },
      { key: rootRun, kind: "run", title: "Current run", state: "finished" },
      { key: priorRun, kind: "run", title: "Prior run", state: "failed", historical: true },
      { key: unrelatedDispatch, kind: "activity", title: "Unrelated dispatch", state: "applied" },
    ],
    edges: [
      { from: "work:other-parent", to: unrelated, relation: "prerequisite" },
      { from: root, to: child, relation: "prerequisite" },
      { from: child, to: grandchild, relation: "prerequisite" },
      { from: root, to: rootDispatch, relation: "dispatch" },
      { from: rootDispatch, to: rootRun, relation: "scheduled" },
      { from: rootDispatch, to: priorRun, relation: "prior attempt" },
      { from: child, to: childDispatch, relation: "dispatch" },
      { from: unrelated, to: unrelatedDispatch, relation: "dispatch" },
    ],
  } }));
  await page.route("**/api/nodes/*", (route) => route.fulfill({ json: { state: "waiting" } }));
  await page.goto((await start()) + "#" + encodeURIComponent(root));
  await openCanvas(page);
  const controls = page.getByRole("group", { name: "Visible nodes" });
  const dependents = controls.getByRole("checkbox", { name: "Dependents", exact: true });
  const dispatches = controls.getByRole("checkbox", { name: "Dispatches", exact: true });
  const pending = controls.getByRole("checkbox", { name: "Pending", exact: true });
  await pending.uncheck();
  assert.equal(await node(child).count(), 0);
  assert.equal(await node(rootDispatch).count(), 0);

  await dependents.check();
  await node(grandchild).waitFor();
  assert.equal(await node(child).count(), 1);
  assert.equal(await node(unrelated).count(), 0);
  assert.equal(await node(childDispatch).count(), 0);

  await dispatches.check();
  await node(childDispatch).waitFor();
  assert.equal(await node(rootDispatch).count(), 1);
  assert.equal(await node(rootRun).count(), 1);
  assert.equal(await node(priorRun).count(), 0);
  assert.equal(await node(unrelatedDispatch).count(), 0);

  await dependents.uncheck();
  assert.equal(await node(grandchild).count(), 0);
  assert.equal(await node(childDispatch).count(), 0);
  assert.equal(await node(rootRun).count(), 1);

  await dependents.check();
  await node(child).press("Enter");
  await page.getByRole("heading", { name: "Child", exact: true }).waitFor();
  assert.equal(await dependents.isChecked(), false);
  assert.equal(await dispatches.isChecked(), false);
  assert.equal(await node(grandchild).count(), 0);
  assert.equal(await node(rootDispatch).count(), 0);
  assert.equal(await pending.isChecked(), false);
  await page.getByRole("button", { name: "Close detail", exact: true }).click();
  assert.equal(await dependents.isVisible(), true);
  assert.equal(await dependents.isDisabled(), true);
  assert.equal(await dispatches.isVisible(), true);
  assert.equal(await dispatches.isDisabled(), true);
  await page.close();
});

scenario("canceled-workflow-hides-detached-activity", async ({ ctx, start }) => {
  const page = await ctx.newPage();
  const workflow = "workflow:azure-cutover", testing = "action:testing", run = "run:testing";
  const node = (key) => page.locator(`.node[data-key="${key}"]`);
  let canceled = false;
  await page.route("**/api/graph", (route) => route.fulfill({ json: {
    project: "canceled-dispatch-fixture",
    nodes: [
      { key: workflow, kind: "workflow", title: "azure-cutover",
        state: canceled ? "cancelled" : "testing", terminal: canceled },
      { key: testing, kind: "activity", title: "testing", state: "linked" },
      { key: run, kind: "run", title: "Test executor", state: "finished" },
      { key: "workflow:other", kind: "workflow", title: "Other work", state: "testing" },
      { key: "action:other", kind: "activity", title: "Other test", state: "linked" },
    ],
    edges: [
      { from: workflow, to: testing, relation: "dispatch" },
      { from: testing, to: run, relation: "scheduled" },
      { from: "workflow:other", to: "action:other", relation: "dispatch" },
    ],
  } }));
  await page.goto(await start());
  await openCanvas(page);
  const filters = page.getByRole("group", { name: "Visible nodes" });
  const cancelledFilter = filters.getByRole("checkbox", { name: "Cancelled", exact: true });
  await filters.getByRole("checkbox", { name: "Activity", exact: true }).check();
  await cancelledFilter.uncheck();
  await node(testing).waitFor();
  await node(run).waitFor();

  canceled = true;
  await node(workflow).waitFor({ state: "hidden" });
  assert.equal(await node(testing).count(), 0);
  assert.equal(await node(run).count(), 0);
  assert.equal(await node("action:other").count(), 1);

  await cancelledFilter.check();
  await node(workflow).waitFor();
  await node(testing).waitFor();
  await node(run).waitFor();
  await page.close();
});

scenario("parallel-progress-and-animated-visibility", async ({ ctx, start }) => {
  const url = await start();
  const progressPage = await ctx.newPage();
  await progressPage.setViewportSize({ width: 390, height: 480 });
  const progressStates = [
    "implementing", "testing", "reviewing", "queued", "waiting_for_artifact",
    "blocked", "failed", "shipped", "cancelled", "awaiting_operator",
  ];
  const progressBatch = { key: "workflow:batch", kind: "workflow", title: "Parallel delivery", state: "executing" };
  let progressProject = "visibility-fixture";
  await progressPage.route(graphUrl, (route) => {
    const nodes = [
      progressBatch,
      { key: "spec:current", kind: "spec", title: "Current spec", state: "published" },
      { key: "spec:previous", kind: "spec", title: "Previous spec", state: "superseded" },
      { key: "evidence:result", kind: "evidence", title: "Result", state: "recorded" },
    ];
    const edges = [
      { from: "spec:current", to: progressBatch.key, relation: "triggered" },
      { from: "spec:current", to: "spec:previous", relation: "prerequisite" },
      { from: "run:track-7", to: "evidence:result", relation: "produced" },
    ];
    for (const [i, state] of progressStates.entries()) {
      const track = { key: "workflow:track-" + i, kind: "workflow", title: "Track " + i, state };
      const work = { key: "work:track-" + i, kind: "work", title: "Work " + i, state: "open" };
      track.terminal = i === 7 || i === 8;
      if (i === 3) track.wait = { kind: "queued" };
      if (i === 4) track.wait = { kind: "prerequisites" };
      if (i === 9) track.decision = "fixture-choice";
      nodes.push(track, work);
      edges.push(
        { from: progressBatch.key, to: track.key, relation: "planned" },
        { from: "spec:current", to: track.key, relation: "prerequisite" },
        { from: work.key, to: track.key, relation: "work" },
      );
      if (i >= 3 && i !== 7) continue;
      const dispatch = { key: "activity:track-" + i, kind: "activity", title: "Dispatch " + i, state: "applied" };
      const run = { key: "run:track-" + i, kind: "run", title: "Executor " + i, state: i < 3 ? "provider" : "finished" };
      nodes.push(dispatch, run);
      edges.push(
        { from: track.key, to: dispatch.key, relation: "dispatch" },
        { from: dispatch.key, to: run.key, relation: "scheduled" },
      );
    }
    return route.fulfill({ json: { project: progressProject, nodes, edges } });
  });
  await progressPage.goto(url);
  const progress = progressPage.getByRole("region", { name: "Workflow progress", exact: true });
  const progressLabels = ["3 Running", "1 Queued", "1 Waiting for prerequisites", "2 Blocked", "1 Complete", "1 Cancelled"];
  const progressDecisions = progressPage.getByRole("button", { name: "Needs you · 1", exact: true });
  await progress.getByText("3 Running", { exact: true }).waitFor();
  assert.deepEqual(await progress.locator("span").allTextContents(), progressLabels);
  await progressDecisions.click();
  await progressPage.locator("#decision-activity").getByRole("button", { name: /Track 9/ }).waitFor();
  await progressDecisions.press("Escape");
  assert.equal(await progressPage.locator('.node[data-kind="run"]').count(), 0);
  const resultNode = progressPage.locator('.node[data-key="evidence:result"]');
  assert.equal(await resultNode.count(), 0);
  assert.equal(await progressPage.locator('.node[data-kind="workflow"][data-running]').count(), 3);
  assert.equal(await progressPage.locator('.node[data-kind="work"][data-running]').count(), 0);
  await progressPage.getByText("Running · implementing", { exact: true }).waitFor();
  const menu = progressPage.locator("#canvas-menu > summary");
  const filter = (name) => progressPage.getByLabel(name, { exact: true });
  const track = (i) => progressPage.locator('.node[data-key="workflow:track-' + i + '"]');
  await menu.click();
  const menuBounds = await progressPage.locator("#canvas-menu .menu-content").boundingBox();
  const composerBounds = await progressPage.locator("#composer").boundingBox();
  assert.ok(menuBounds.y >= 0 && menuBounds.y + menuBounds.height <= composerBounds.y);
  await progressPage.setViewportSize({ width: 976, height: 358 });
  const shortMenu = await progressPage.locator("#canvas-menu .menu-content").boundingBox();
  const shortComposer = await progressPage.locator("#composer").boundingBox();
  assert.ok(shortMenu.y + shortMenu.height <= shortComposer.y);
  await progressPage.setViewportSize({ width: 390, height: 480 });
  const movement = await progressPage.evaluate(async () => {
    const node = document.querySelector('[data-key="workflow:track-9"]');
    const checkbox = document.querySelector('#visibility-options input[value="completed"]');
    const key = "telos:visibility-fixture:layout";
    const top = () => Number.parseFloat(node.style.top);
    const start = top();
    checkbox.click();
    const immediate = top();
    const end = JSON.parse(localStorage.getItem(key)).positions[node.dataset.key].y;
    const samples = [];
    let connected = true;
    const started = performance.now();
    while (performance.now() - started < 340) {
      await new Promise(requestAnimationFrame);
      const y = top();
      samples.push(y);
      const x = Number.parseFloat(node.style.left);
      connected &&= [...document.querySelectorAll("#edges path")].some((edge) => {
        if (edge.textContent !== "planned") return false;
        const tip = edge.getPointAtLength(edge.getTotalLength());
        return [[x, y + node.offsetHeight / 2], [x + node.offsetWidth, y + node.offsetHeight / 2],
          [x + node.offsetWidth / 2, y], [x + node.offsetWidth / 2, y + node.offsetHeight]].some(
          ([portX, portY]) => Math.hypot(tip.x - portX, tip.y - portY) < 0.2,
        );
      });
    }
    return { start, immediate, end, samples, connected };
  });
  assert.equal(movement.immediate, movement.start);
  assert.notEqual(movement.start, movement.end);
  assert.ok(movement.samples.some((y) => y !== movement.start && y !== movement.end));
  assert.equal(movement.samples.at(-1), movement.end);
  assert.equal(movement.connected, true);
  await progressPage.emulateMedia({ reducedMotion: "reduce" });
  await filter("Completed").check();
  assert.equal(await track(9).evaluate((node) => Number.parseFloat(node.style.top)),
    await progressPage.evaluate(() => JSON.parse(localStorage.getItem("telos:visibility-fixture:layout"))
      .positions["workflow:track-9"].y));
  await progressPage.emulateMedia({ reducedMotion: "no-preference" });
  await filter("Pending").uncheck();
  await filter("Blocked").uncheck();
  await filter("Completed").uncheck();
  await filter("Cancelled").uncheck();
  await progressPage.locator('.node[data-key="spec:current"]').waitFor();
  assert.equal(await progressPage.locator('.node[data-key="spec:previous"]').count(), 0);
  assert.equal(await progressPage.locator('.node[data-kind="workflow"]').count(), 5);
  await track(9).waitFor();
  assert.deepEqual(await progress.locator("span").allTextContents(), progressLabels);
  await filter("Show active").check();
  assert.equal(await progressPage.locator('.node[data-kind="run"]').count(), 3);
  assert.equal(await progressPage.locator('.node[data-kind="run"][data-running]').count(), 3);
  await filter("Activity").check();
  assert.equal(await progressPage.locator('.node[data-key="run:track-7"]').count(), 0);
  await filter("Completed").check();
  await progressPage.locator('.node[data-key="run:track-7"]').waitFor();
  await resultNode.waitFor();
  await filter("Activity").uncheck();
  await resultNode.waitFor({ state: "hidden" });
  await menu.press("Escape");
  assert.equal(await menu.evaluate((summary) => summary === document.activeElement), true);
  await progressPage.reload();
  await progress.getByText("3 Running", { exact: true }).waitFor();
  await menu.click();
  assert.equal(await filter("Show active").isChecked(), true);
  assert.equal(await filter("Pending").isChecked(), false);
  assert.equal(await filter("Blocked").isChecked(), false);
  await menu.press("Escape");
  progressProject = "visibility-fixture-other-project";
  await track(3).waitFor();
  await menu.click();
  assert.equal(await filter("Show active").isChecked(), false);
  assert.equal(await filter("Pending").isChecked(), true);
  await progressPage.close();
});

scenario("narrow-canvas-fit", async ({ ctx, start }) => {
  const url = await start();
  const narrowPage = await ctx.newPage();
  await narrowPage.setViewportSize({ width: 360, height: 480 });
  const chain = Array.from({ length: 12 }, (_, i) =>
    ({ key: "workflow:chain-" + i, kind: "workflow", title: "Stage " + i, state: "waiting" }));
  await narrowPage.route(graphUrl, (route) => route.fulfill({ json: {
    project: "narrow-layout-fixture",
    nodes: chain,
    edges: chain.slice(1).map((next, i) =>
      ({ from: chain[i].key, to: next.key, relation: "prerequisite" })),
  } }));
  await narrowPage.goto(url);
  await openCanvas(narrowPage);
  await narrowPage.getByRole("button", { name: "Fit", exact: true }).click();
  assert.equal(await narrowPage.locator(".node").evaluateAll((nodes) =>
    nodes.every((node) => {
      const bound = node.getBoundingClientRect();
      return bound.left >= 0 && bound.right <= innerWidth;
    })), true);
  await narrowPage.close();
});

scenario("pinned-revision-history-and-focus", async ({ ctx, start }) => {
  const url = await start();
  const historyPage = await ctx.newPage();
  const firstSpec = "telos:spec:fixture:1", nextSpec = "telos:spec:fixture:2";
  let advanced = false;
  await historyPage.route(graphUrl, (route) => route.fulfill({ json: {
    project: "revision-history-fixture",
    nodes: [
      { key: firstSpec, id: "fixture", kind: "spec", revision: 1, title: "Game",
        state: advanced ? "superseded" : "published", historical: advanced },
      ...(advanced ? [{ key: nextSpec, id: "fixture", kind: "spec", revision: 2, title: "Game", state: "published" }] : []),
      { key: "interview:a", id: "a", kind: "interview", title: "Game", brief_title: "Add a scout",
        state: advanced ? "published" : "awaiting_review", change: true, historical: advanced, base_ref: firstSpec },
      { key: "interview:b", id: "b", kind: "interview", title: "Game", brief_title: "Add a healer",
        state: "awaiting_review", change: true, base_ref: firstSpec },
    ],
    edges: [
      { from: firstSpec, to: "interview:a", relation: "revises" },
      { from: firstSpec, to: "interview:b", relation: "revises" },
    ],
  } }));
  await historyPage.route("**/api/nodes/*", (route) => route.fulfill({ json: {
    id: "fixture", revision: 1, body: "First approved revision", actions: [],
  } }));
  await historyPage.route("**/api/specs/fixture/revisions/*", (route) =>
    route.fulfill({ json: { body: route.request().url().endsWith("/1")
      ? "First approved revision" : "Second approved revision" } }));
  await historyPage.goto(url);
  const oldCard = historyPage.locator('.node[data-key=' + JSON.stringify(firstSpec) + ']');
  const currentCard = historyPage.locator('.node[data-key=' + JSON.stringify(nextSpec) + ']');
  await oldCard.waitFor();
  await historyPage.getByRole("button", { name: /Change Add a scout/ }).waitFor();
  await historyPage.getByRole("button", { name: /Change Add a healer/ }).waitFor();
  const position = (card) => card.evaluate((node) => [node.style.left, node.style.top]);
  const originalPosition = await position(oldCard);
  await oldCard.focus();
  await oldCard.evaluate((node) => { window.originalSpecCard = node; });
  advanced = true;
  await currentCard.waitFor();
  assert.deepEqual(await position(currentCard), originalPosition);
  assert.ok(await currentCard.evaluate((node) => node === window.originalSpecCard && node === document.activeElement));
  assert.equal(await oldCard.count(), 0);
  assert.equal(await historyPage.locator('.node[data-key="interview:a"]').count(), 0);
  await historyPage.locator('.node[data-key="interview:b"]').getByText(/Based on r1/).waitFor();
  await historyPage.locator('.node[data-key="interview:b"]').press("Enter");
  await historyPage.getByRole("button", { name: "Based on r1", exact: true }).waitFor();
  await historyPage.getByRole("button", { name: "Current r2", exact: true }).waitFor();
  await historyPage.getByText("Compare r1 with r2", { exact: true }).click();
  await historyPage.locator("#panel .diff").getByText("+ Second approved revision", { exact: true }).waitFor();
  await historyPage.goto(url + "#" + encodeURIComponent(firstSpec));
  await historyPage.reload();
  await historyPage.locator("#panel").getByText("First approved revision", { exact: true }).waitFor();
  assert.equal(decodeURIComponent(new URL(historyPage.url()).hash), "#" + firstSpec);
  await historyPage.close();
});

scenario("root-node-visibility", async ({ ctx, start }) => {
  const page = await ctx.newPage();
  let edges = [
    { from: "brief:root", to: "work:pending", relation: "prerequisite" },
    { from: "brief:root", to: "work:blocked", relation: "prerequisite" },
    { from: "brief:root", to: "work:done", relation: "prerequisite" },
    { from: "brief:root", to: "work:cancelled", relation: "prerequisite" },
    { from: "brief:root", to: "work:history", relation: "prerequisite" },
  ];
  const nodes = [
    { key: "brief:root", kind: "brief", title: "Root brief", state: "waiting" },
    { key: "spec:published", kind: "spec", title: "Published spec", state: "published", terminal: true },
    { key: "brief:blocked", kind: "brief", title: "Blocked root", state: "blocked" },
    { key: "brief:done", kind: "brief", title: "Completed root", state: "done" },
    { key: "brief:cancelled", kind: "brief", title: "Cancelled root", state: "cancelled" },
    { key: "brief:history", kind: "brief", title: "Historical root", state: "done", historical: true },
    { key: "work:pending", kind: "work", title: "Pending child", state: "waiting" },
    { key: "work:blocked", kind: "work", title: "Blocked child", state: "blocked" },
    { key: "work:done", kind: "work", title: "Completed child", state: "done" },
    { key: "work:cancelled", kind: "work", title: "Cancelled child", state: "cancelled" },
    { key: "work:history", kind: "work", title: "Historical child", state: "done", historical: true },
  ];
  await page.route(graphUrl, route => route.fulfill({ json: { project: "root-visibility", nodes, edges } }));
  await page.route("**/api/nodes/*", route => route.fulfill({ json: { state: "waiting" } }));
  await page.goto((await start()) + "#" + encodeURIComponent("brief:root"));
  await openCanvas(page);
  for (const label of ["Pending", "Blocked", "Completed", "Cancelled"])
    await page.getByLabel(label, { exact: true }).uncheck();
  const node = key => page.locator('.node[data-key="' + key + '"]');
  await node("brief:root").waitFor();
  await node("spec:published").waitFor();
  for (const key of ["brief:blocked", "brief:done", "brief:cancelled", "brief:history", "work:pending"])
    assert.equal(await node(key).count(), 0, key);
  await page.getByLabel("Dependents", { exact: true }).check();
  await node("work:pending").waitFor();
  for (const key of ["work:blocked", "work:done", "work:cancelled", "work:history"])
    assert.equal(await node(key).count(), 0, key);
  await page.getByLabel("Blocked", { exact: true }).check();
  await node("brief:blocked").waitFor();
  await node("work:blocked").waitFor();
  await page.getByLabel("Completed", { exact: true }).check();
  await node("brief:done").waitFor();
  await node("work:done").waitFor();
  await page.getByLabel("Cancelled", { exact: true }).check();
  await node("brief:cancelled").waitFor();
  await node("work:cancelled").waitFor();
  assert.equal(await node("work:history").count(), 0);
  edges = edges.filter(edge => edge.to !== "work:pending");
  await page.reload();
  await node("work:pending").waitFor();
});
