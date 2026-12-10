# Telos proposal lifecycle and revision history

Status — proposed

The canvas should show the current published specification, changes that still need attention, and delivery work. An operator should be able to trace any published revision back to its brief and approved proposal from the details panel.

Today the graph emits a brief, an interview, and a card labelled **Proposed** for every recorded proposal. A finished interview can disappear under **Completed**, leaving its brief and proposals behind. The canvas already supports a dotted **Published as** connection across a hidden interview. The lifecycle and history views define when that connection has visible endpoints.

## Lifecycle

A change is one submitted brief and the interview that handles it. An amendment pins the exact base spec revision. Different briefs against the same spec remain distinct changes, even when they share a base.

| Recorded event or state | Change and brief | Proposal history |
| --- | --- | --- |
| Brief submitted or feedback being assessed | Open. Show the real stage or blocker. | Keep earlier proposals available in order. |
| Current interview asks for an answer | Open. Show **Waiting for your answer**. | Earlier proposals retain their recorded outcomes. |
| Current visit offers a proposal for decision | Open. Show **Awaiting review**. | That proposal is the current one and carries the review controls. |
| A request for changes is accepted | Open. Show the next assessment stage. | Label the reviewed proposal **Changes requested**. Link the recorded feedback. |
| A newer proposal replaces an earlier one | Open. Present the latest actionable proposal. | Label a replaced proposal **Superseded** when there is no more specific recorded outcome for it. |
| Approval is recorded and publication is pending | Open. Show **Publishing** or the publication blocker. | Label the approved proposal **Approved · awaiting publication**. |
| Publication is recorded | Complete. Link to the exact published revision. | Label the matching proposal **Published as rN**. Preserve earlier outcomes. |
| A failed interview is explicitly archived | Closed. Show **Archived** in history. | Preserve the proposals and the recorded failure. |

Requesting changes resolves that proposal visit. The brief remains open while the interview continues. Publication completes the brief even when implementation, testing, or review of that revision is still running. A retryable failure leaves the brief open. If a workflow provides an explicit cancellation or withdrawal, preserve that outcome in history.

## Canvas and filters

- Show one card per current published spec. Use the spec's stable identity for its saved canvas placement. The card displays its current revision and opens that exact revision by default.
- Show one card per open change. Title it from the brief. Its status and actions come from the interview or decision that currently owns the change. The brief, interview, and current proposal share this card in the default view.
- Place an open amendment near its base. When the base is an older revision, the card displays **Based on rN** and opens that exact revision on request. Different open amendments remain visible independently.
- Fold resolved changes, standalone proposal cards, and superseded spec revisions into history in the default view. Add **Show history** to the Canvas controls, off by default. It makes historical cards eligible for display. **Completed** can then filter published briefs, finished interviews, and resolved proposals. Archived records remain accessible through history and saved detail links.
- Keep current published specs and outstanding operator decisions discoverable under the existing visibility rules. Delivery work continues to show its pinned spec revision. If its spec node represents the lineage head, identify an older pinned revision on the work card or link, with a way to open that exact revision.
- When a brief and its published revision are both visible with the interview collapsed or filtered out, show **Published as** through the recorded publication. When the brief is hidden, the spec's **Revisions** drawer still exposes it. A brief that produced r2 remains attributable to r2 after r3 becomes current.
- Publication advances the current spec card in place and moves the resolved change into history. Keep selection stable during refresh. Preserve older revision links and any composer attachment that pins a revision. Advance the displayed head and pinned references independently.

## Details and comparisons

An open change opens its current stage, original brief, interview transcript, latest proposal if present, and **Proposal history**. Show review controls only on the actionable proposal. A historical proposal opens the document and its recorded disposition. Keep **Request changes** routed to the composer and **Approve** beside the proposal being reviewed.

A spec opens its document and **Revisions** drawer. List revisions newest first with their originating brief where recorded. Each entry opens the exact revision and links to the approved proposal and transcript where available. Specs published directly through the CLI are part of the revision history, using their recorded source when available.

Keep both comparison targets available where they exist. Use the pinned base for the first amendment proposal, and the previous proposal for subsequent rounds. Let the operator choose the pinned base explicitly. Identify both sides by revision or proposal visit. For a first proposal without a base, show the full document.

## Projection and compatibility

Derive the lifecycle from recorded workflow transitions, archive receipts, and exact publication references. Match an approval to its proposal visit and recorded draft identity. Match a publication to the approved proposal and the emitted spec revision. Apply the same rules to projects created before this change. Preserve an unknown outcome when the available records cannot establish a match.

Keep the existing workflow instance, draft, spec revision, and Work keys as the identities used for detail reads, bookmarks, approval, attachments, delivery, and evidence. Use the change card and spec head as display projections. The revision attached to the composer and the revision supplied to implementation stay explicit. Historical rows and canvas links resolve to the original records.

The Telos interview and publication records supply this projection for built-in interviews. For custom workflows, use explicit lifecycle and publication links when the workflow records them. Other workflow briefs continue to follow their own workflow states.

## Acceptance

1. Publish three revisions of one spec through three briefs. The default canvas shows one current spec card in its saved location and folds all three finished briefs and their proposals into history. Open r1, r2, and r3 from **Revisions** and verify their originating briefs.
2. Request changes on the first proposal of a new amendment, then produce and approve a second proposal. Show both documents and their distinct outcomes in **Proposal history**. While publication is blocked, the amendment remains open and the approved proposal stays inspectable.
3. Publish while delivery is still running. The change closes and the delivery card keeps its exact tested revision. Publishing a later revision does not change prior delivery, evidence, selection of an old revision, or the composer's pinned base.
4. Open two amendments on the same base. Each retains its own brief, draft, comparisons, and decision. The existing stale approval and publication checks still apply.
5. Turn **Show history** on and toggle **Completed**. Verify that finished cards can be hidden, history remains readable in details, and a visible brief still reaches its exact published spec through a filtered interview.
6. Reload a project with old proposal bookmarks, a failed archived interview, and a CLI-published spec. Verify that the exact documents remain inspectable and the UI assigns outcomes only where recorded evidence supports them.
