# Telos project canvas

The project opens on a freely navigable graph of intent, spec revisions, derived work and execution evidence. The interview takes place on that same canvas. The [interview CLI](telos-interview.md) owns the meaning of every operation.

## Running it

From a project checkout, run `servitor web [--port PORT]`. The command starts a foreground Node.js HTTP server bound to 127.0.0.1 and prints its URL once it is listening. Use 4317 by default and accept port 0 for an OS-assigned port. A bind error exits nonzero. Opening the URL or restarting the server has no workflow side effects.

The web server requires Node.js 22 or later. It uses the checked-in assets and Node’s standard library. Put the checkout’s `bin` directory on PATH and install the CLI prerequisites. Structured Copilot runs have a separate dependency on the pinned SDK. [Copilot setup](../README.md#copilot-permissions)

The project controller runs independently with `servitor run`. The web server can inspect interviews and record decisions while the controller is stopped. Automatic stages continue when the controller runs. The UI describes an assessment as pending until it has evidence of progress.

## Operator experience

[Proposal lifecycle and revision history spec](telos-revision-history.md)

A workflow stage with a [decision request](servitor.md#workflow-decisions) marks its node **Waiting for you**. Turn on **Activity** in the **Canvas** menu to list open requests. Drag a waiting node onto the composer or use **Attach decision** from its details. Button choices stay with the request and its subject. Choices that accept text use the composer and keep separate drafts for each request.

Failed workflow nodes offer **Retry** on the canvas and in their details. When Servitor cannot establish the previous outcome, the node shows **Investigating**. Recovery questions appear on that node and use the same decision controls. [Workflow retry and recovery](servitor.md#workflow-retry-and-recovery)

- **Composer.** The textbox starts at the center of an empty canvas and docks at the bottom after the first submission. Choose a workflow beside Send, or attach a waiting decision to respond to that visit. Drag a spec node onto the textbox or use **Revise specification** to attach that exact revision to a workflow that accepts specs. Click an attachment to inspect it. Switching workflows, attaching a node, and using **×** to detach all keep the visible draft. **Restore saved draft** retrieves text saved for the destination before it was replaced. Submission stays disabled if the attached visit has advanced elsewhere.
- **Growing graph.** Telos shows a card for each open change and the current revision of each specification. The change card carries the brief, interview, and active proposal. **Answer** routes the composer to the interview visit. Publication closes the change and moves its records into history. **Show history** expands those records on the canvas, and the spec’s **Revisions** drawer opens exact historical revisions. Derived Work continues to reference its pinned revision.
- **Activity in place.** Running executors appear on their owning workflow, interview or Work node. The active node has a traveling border highlight and a running label. With reduced motion, the border stays steady. **Show active** in the **Canvas** menu reveals the running executor nodes. **Activity** reveals other execution records. **Pending**, **Blocked**, **Completed**, and **Cancelled** filter the canvas. Current published specs stay visible. Selected nodes and open operator decisions stay visible. Evidence requires a visible connection even when its details are open. You can inspect hidden evidence through its linked records. The progress summary counts leaf workflows, interviews and standalone Work across the project, including tracks hidden by filters. Visibility settings are saved per project in the browser.
- **Connections.** The selected node groups its links in **Prerequisites**, **Dependents**, **Context**, and **Dispatch history** drawers. Dispatch history is collapsed by default and lists the recorded dispatches separately from context links. Prerequisites and dependents show live statuses. The canvas hides a prerequisite edge when a longer chain of visible prerequisite edges reaches the same node. When filters hide intermediate nodes, dotted canvas links preserve prerequisite chains and connect briefs to the exact specs they published through hidden interviews. The connection drawers list recorded relationships. Edges are dimmed by default. Selecting a node highlights its direct connections. Prerequisites use solid blue edges, dependents use dashed amber edges, and context connections use neutral edges.
- **Spatial interaction.** Pan, zoom, drag a node, follow a connection, or fit the selected cluster. **Arrange now** arranges and fits the visible graph from left to right with prerequisites before their dependents. **Auto-layout** does this whenever visible nodes or connections change, including through filters in the **Canvas** section under the header. Expand it once to use the controls while you inspect nodes or move around the graph. The zoom controls stay on the canvas. Turn it off to keep node positions when the graph changes. Nodes and connections move together, or settle immediately with reduced motion. The canvas saves the layout and the automatic layout setting for this project. Place new neighbors in nearby open space. Existing nodes and the viewport stay put while someone reads, types or drags. Brief animation may reveal a new branch. Honor reduced motion. Store manual positions and viewport locally per project. Moving a node changes presentation only.
- **Focus.** Zoomed out, show titles, relationships and which subjects need attention. Selecting a node opens its detail in place or in an anchored reading panel. A bookmark restores that subject in its graph context. Support keyboard traversal of connected nodes, explicit zoom and fit controls, and touch navigation. Returning from a document restores the same location.
- **Questions.** The details panel displays the interpreter’s Markdown questions together. The brief and pinned spec are available through the graph. One Markdown reply covers the round and can challenge a premise.
- **Resize.** Drag the grip at the top of the composer to change the textbox height. Drag the details panel’s left edge to change its width, or its top edge on a narrow screen to change its height. With either grip focused, use the arrow keys to resize and Home or End to reach the size limits.
- **Draft review.** Display the full proposed document and a line diff. For the first proposal against an existing spec, compare with the pinned base. For subsequent proposals, compare with the previous proposal by default and offer the base as an alternative. For the first proposal for a new spec, open the document directly. Identify both sides of each comparison. Distinguish additions and deletions using text markers as well as color. Route Request changes to the composer and keep approval beside the displayed proposal.
- **Waiting and completion.** Keep the last substantive exchange visible during assessment or publication. Show any controller blocker verbatim as text. On publication, link to the exact published spec revision. Make the chronological transcript available throughout. Render Markdown safely, with raw HTML disabled. All decisions must work with a keyboard.

## Implement a published spec

[Enable approval-driven delivery](actualization.md#approval-driven-delivery) once for the project. Each eligible proposal shows its delivery criteria and destination branch. Approval publishes the spec and queues planning. The canvas shows delivery progress, planned Work, prerequisites, and the verified commit or blocker. Projects using the existing single-spec configuration can [define obligations explicitly](actualization.md#single-spec-delivery).

For other specs, use **Implement this revision** in the details panel to queue a delivery from that exact revision. The checkout needs an existing Git commit. The controller creates one Work item, then dispatches implementation, testing, and review through Codex. The resulting candidate is integrated into the local delivery branch shown on the request. Work acceptance remains a separate decision.

## Graph data

`servitor telos graph` returns the project snapshot served at `GET /api/graph`. Use `servitor telos graph --node KEY` or `GET /api/nodes/{key}` for the selected subject. Project from the existing component records. Give each node a stable typed identity and a detail reference. Each edge has a source, target and explicit relationship, such as a Work revision derived from a spec revision, a run associated with that Work, or evidence cited by its acceptance. Preserve the same node when several paths reach it. Only draw relationships supported by stored references. Include records created through the CLI or another workflow, even when they have no interview. Keep full documents and logs in detail reads.

Refresh the visible project graph while the page is active, including when a previously idle project gains work elsewhere. Reconcile updates by identity. If the projection lacks a link needed to show a planning handoff, expose that missing relationship at its owning component before depicting it. Browser layout and selection survive refresh independently of domain state.

## HTTP and CLI contract

Use same-origin JSON requests under `/api`. IDs are opaque and URL-encoded as path segments. Each route invokes a fixed command using `spawn` with an argument array and the project cwd. Pass Markdown on stdin using the CLI’s file option with `-`. Return the CLI snapshot or receipt as JSON. Collect CLI list output into a JSON array, including an empty array when there are no rows.

| Method and path | Request | CLI operation |
| --- | --- | --- |
| GET /api/graph | — | telos graph |
| GET /api/nodes/{key} | — | telos graph --node KEY |
| GET /api/runs/{id}/progress | Optional attempt ID or latest and byte cursor after | run progress RUN_ID [ATTEMPT_ID [CURSOR]] |
| POST /api/interviews | id, brief, and either title or spec_id + expected_revision | project brief --file - |
| GET /api/interviews/{id} | Optional history=1 | telos interview show, optionally --history |
| POST /api/interviews/{id}/answer | expected, operation_id, answer | telos interview answer |
| POST /api/interviews/{id}/request-changes | expected, operation_id, changes | telos interview request-changes |
| POST /api/interviews/{id}/approve | expected, operation_id, draft_revision | telos interview approve |
| POST /api/interviews/{id}/archive | expected | telos interview archive |
| GET /api/specs | — | telos spec list, projected to id, title and current_revision |
| GET /api/specs/{id}/revisions/{revision} | — | telos spec show --id ID --revision REV |
| POST /api/implementations | spec_id, spec_revision, operation_id | telos implement |
| GET /api/decisions/{id} | — | workflow decision show --id ID |
| POST /api/decisions/{id}/response | expected, choice, operation_id, and subject or text when required | workflow decision respond --id ID --file - |
| POST /api/workflow/nodes/{action}/retry | expected, attempt, operation_id | workflow retry --id ACTION --expected VISIT --attempt ATTEMPT --operation-id UUID |
| POST /api/actualizations/{id}/retry | Empty JSON object for the compatibility planning action | actualization retry --instance ID |

`project brief` starts the workflow configured at `entry_points.brief` or the default Telos interview when that entry is absent. For a workflow retry, take the action UUID, expected visit, and attempt UUID from the graph’s `retry` descriptor and supply a new operation UUID. The **Notices** menu in the header records every banner for this project in the browser, including errors and confirmations. The banners fade automatically. If acknowledgement is lost, **Retry submission** stays in **Notices** and replays the same request until the outcome is confirmed. A stale visit or attempt returns HTTP 409.

An assessment whose executor failed can be archived from its detail panel. The controller retires the failed action while retaining its result and the interview history. Archived interviews are available through **Show history** on the canvas. Inspect them through a saved detail URL or `servitor telos interview show --id ID --history`. To archive from the CLI, use `servitor telos interview archive --id ID --expected SEQ`.

The browser generates an interview ID before submitting start. A retry sends the same ID and body. For decisions, it generates one operation ID per submission and freezes the whole payload, including the displayed sequence and draft digest. A successful write returns HTTP 200 and the original CLI receipt, including on replay. The browser then fetches the latest snapshot. Use the snapshot’s actions to render the available controls.

The browser keeps unsent text and any unacknowledged submission across reloads in the same tab, scoped to project, interview and visit. After an ambiguous network failure, retry the identical payload. A stale decision triggers a refresh and preserves the operator’s text for explicit reuse. Never apply old feedback to a new visit automatically. Approval always echoes the digest supplied with the draft the operator reviewed.

Poll visible interviews during assessing and publishing, with at most one snapshot request in flight per view. Refresh on navigation, focus, and after a write. Ignore late responses for a previous interview or an older sequence. Fetch history on demand for the transcript or comparison. A second tab’s decision becomes visible on refresh. The web server keeps no durable interview state.

**Needs you** opens the current operator decisions even when canvas activity is hidden. Opening an interview question or a decision with a single text action attaches that visit to the composer. Opening an approval shows the proposal or candidate in the details panel.

The canvas distinguishes queued work, unfinished prerequisites, and failed or unresolved prerequisites. When several dependency paths lead to the same failure, Details links to the failure once. The **Prerequisites** drawer still shows the recorded direct relationships. An open change or delivery pinned to an older spec shows its base and the current revision. Open the comparison to load both exact revisions.

The **Execution** section shows the current workflow stage, child tracks, and recorded attempt timing. It polls the selected run while the page is visible and keeps earlier output available by run and attempt. A quiet provider can show **No output received yet**. Provider adapters can publish operator-visible text by calling `"$SERVITOR_PROGRESS" "message"` during a scheduled attempt. Keep prompts, credentials, internal reasoning, and structured results out of this stream. Servitor stores up to 256 KiB per attempt in its local state directory and marks truncation. Progress reads require a run linked to the current project.

## Project identity and errors

Include a stable project identifier in the graph snapshot for scoping saved browser input and layout. The graph supplies interview discovery and summary data. A detail read loads the selected subject.

The browser sends the graph’s project identifier in the X-Servitor-Project header on writes. A project change returns 409. The server requests machine-readable CLI exit codes for missing records (44), conflicts (49), and busy storage (75). HTTP errors carry a code and message. Invalid input returns 400, an unknown record returns 404, a stale decision returns 409, busy storage returns 503, and unexpected CLI failures return 500. A controller blocker in a valid snapshot still returns 200. Implementation requests return 422 with `git_required` when the checkout has no Git commit or `actualization_enabled` when the spec is configured for actualization.

## Serving boundary

This release serves one trusted operator through loopback or an SSH tunnel. The backend accepts only its configured local Host values and same-origin JSON writes. Serve a fixed set of assets, keep API responses uncached, and never take an executable, filesystem path, or project cwd from a request. Network-facing deployment and authentication are separate decisions.

## Acceptance

1. From a clean clone, start the UI without installing browser or server packages. Run the ordinary CLI on a machine without Node.
2. Use the browser to revise an existing spec. Answer a question, request a change, compare both drafts, approve, and open the exact published revision. The published Markdown equals the approved draft.
3. Drop the response after a decision commits. Reload and retry. The CLI returns the original receipt and history contains one transition.
4. Open the same draft in two tabs. Request changes in one, then try approving the old draft in the other. The stale approval fails and the newer proposal remains available.
5. Restart the web server mid-interview and stop the controller during assessment. The browser can recover the snapshot, shows the pending stage, and observes progress when the controller restarts.
6. Exercise a fresh project with no interviews, a new spec without a base, a controller blocker, and two projects served successively on the same origin. Saved input stays associated with the right project.
7. Complete the question and review flows on a narrow screen and using only the keyboard. Markdown containing raw HTML or scripts displays without executing it.
8. From the empty canvas, submit a brief and follow its interview through publication. In a project with a planning workflow, observe derived tasks branch from the pinned revision and open a task’s execution evidence. In a project without planning, the published revision acquires no invented tasks.
9. Move a task, focus a draft, and start typing. Let a sibling run finish and a new task appear. The new activity becomes visible without moving the task, stealing focus or disturbing the draft. Reload and recover the same project layout.
