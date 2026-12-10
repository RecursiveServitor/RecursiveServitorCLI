# Telos operator visibility

**Status** · Proposed. Reviewed against `9478ac2`.

The canvas should tell the operator which decisions need attention, what Servitor is doing, and which specification revision each activity serves. It should stay usable while several tracks run and the operator writes a brief. The [proposal lifecycle and revision history](../telos-revision-history.md) defines which changes and proposals are current.

## 1. Make decisions reachable from the overview

The current progress count includes workflow decisions and interviews awaiting an answer or review. The separate decision list uses a narrower predicate and disappears when Activity is off. A synthetic fixture against the UI functions reproduced a count of two with one list entry, hidden under the default filter. [Progress and decision handling](../../web/public/app.js#L645-L709)

- Make **Needs you · N** an actionable count in the project overview. The count and list use the same set of unresolved decisions and are independent of canvas filters. Include interview questions and proposal reviews alongside decisions from custom workflows. Show what is being asked and identify the exact visit and subject.
- Selecting a text decision attaches that visit to the composer and preserves the text already entered. Selecting an approval opens the exact proposal or candidate with its controls. An unrelated refresh leaves the composer destination alone. If the visit has since closed, show that it has closed and keep the text available.
- Keep acknowledgement and submission retries in **Notices**. A pending acknowledgement stays discoverable there after its banner fades. Resubmission uses the original operation ID.

## 2. Show live execution on the selected node

Selecting a running node should show its current step, time in that step, time in the active attempt, and elapsed time since the enclosing delivery started where applicable. Show the actual provider and the checkpoint or candidate when recorded. A delivery with parallel tracks shows a compact list of current steps. Selecting a track opens its execution in the same inspector.

Read timestamps from recorded transitions and provider attempts. A retry starts a new attempt clock and keeps the delivery clock continuous. Terminal clocks freeze at their recorded end times. Missing timestamps display as unavailable. [Attempt records](../../run#L36-L45) · [Current inspector](../../web/public/app.js#L1333-L1424)

Add a project-scoped, bounded progress feed keyed by attempt, separate from the structured result. Provider adapters can emit operator-visible progress. Start with cursor-based polling while the selected execution is open. Resume from the last cursor after reconnect and indicate any gap. Render output as plain text, keep the previous attempt's output available across retries, and let the operator pause automatic scrolling. Resolve attempt IDs from project records and exclude prompts and internal reasoning from the feed. A quiet provider shows **No output received yet**. A stalled observation reports when it was last refreshed. Neither condition changes the run outcome.

## 3. Explain waiting and preserve revision identity

The UI currently derives activity by following dispatch and execution edges. Several distinct states fall into **Pending**, and prerequisite blocking can point to an intermediate node. Move the explanation into a common read projection backed by recorded facts, so the canvas and inspector agree. [Status classification](../../web/public/app.js#L555-L618) · [Blocker projection](../../lib/telos-graph#L290-L308)

| Display | What it explains |
| --- | --- |
| **Queued** | Work is eligible or dispatched and waiting to start. Show a recorded wait reason when available. |
| **Waiting for prerequisites** | Show which upstream work is unfinished. |
| **Blocked by prerequisite** | Link directly to the failed or unresolved upstream work. Keep the recorded direct dependencies in Details. |
| **Investigating outcome** | Show the recovery activity and its attempt when available. |
| **Working from r3 · current spec r4** | Open the pinned revision and offer a comparison with the current one. |

Keep a stable canvas identity for the spec card while decisions, executions, and evidence retain their exact pinned revisions. A new spec head leaves existing work pointed at its original revision. Keep history folded by default and preserve canvas connections that bridge hidden nodes.

## 4. Keep background refreshes out of the operator's way

An unchanged response still calls the draw path and refreshes the selected detail. Edge drawing replaces its SVG paths, and graph and node reads both invoke the graph command. The unchanged draw path was confirmed with synthetic inputs. Browser rendering cost remains unmeasured. [Refresh and polling](../../web/public/app.js#L2015-L2080) · [Edge rendering](../../web/public/app.js#L493-L549) · [Web read routes](../../web/server.mjs#L124-L148)

Start by skipping the render when nothing meaningful changed. Separate topology, status, selected detail, and output updates so a status change or log line can leave the camera, selected node, inspector scroll, keyboard focus, and composer in place. Fetch revision history when opened. Measure large projects before changing polling cadence or replacing the graph read path.

## First implementation slice

Deliver the **Needs you** list, the **Execution** section, and the unchanged-snapshot render guard together. Follow with the richer wait and blocker projection, revision comparisons, and narrower graph reads.

### Acceptance

- In a short viewport with ten parallel tracks and the details panel open, reach all decisions with Activity off. Include a custom workflow requesting text and a proposal awaiting approval. Verify the decision list and composer remain reachable with the keyboard.
- Draft a brief while other work runs. Attach and detach a text decision without losing text. Trigger an unrelated refresh, then close the decision from another client. Verify the composer preserves the draft and explains the closed visit.
- Exercise a provider that emits progress and a quiet provider. Check that the selected node shows the right step, clocks, and provider, and that reconnecting does not duplicate output. Delay graph refresh while progress arrives.
- Retry a failed prerequisite from its retained checkpoint. Verify its prior attempt stays inspectable, its dependents remain blocked until the prerequisite integrates, and the existing batch continues afterward.
- Replay identical graph snapshots while the inspector is open. Verify the edge elements, focus, scroll, and composer are preserved. Publish a newer revision while work is running on an older one and verify that the spec card stays in place and the work still opens its pinned revision.
