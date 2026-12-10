# From operator intent to delivery

**Status** · Implemented. See [Approval-driven delivery](../actualization.md#approval-driven-delivery).

In a configured project, the operator submits a brief, answers any clarifying questions, and approves a Telos proposal. Servitor then plans the necessary Work, runs independent items concurrently, verifies the combined candidate, and advances the authorized delivery branch. Approval is the last required operator action in a successful delivery.

Today, approval publishes a spec. Actualization starts from a configured spec ID and the obligation definitions already recorded for its current revision. This change joins those two entry points. [Interview CLI](../telos-interview.md) · [Actualization](../actualization.md)

## Project setup and authority

Authorize automatic delivery once per project. Extend the existing project configuration with a mode that applies to newly approved interview proposals across the project. A minimal shape is:

```json
{
  "mode": "approved-specs",
  "target": "refs/heads/delivery",
  "provider": "codex",
  "parallel": 2
}
```

The target is an existing local branch suitable for the current publication gate. The provider supports structured results. The parallel limit applies to active Work items in a batch, as it does today. The controller must be running to process interviews and deliveries.

Projects with the existing `spec_id` configuration keep their current behavior. A project can select either the existing single-spec mode or the new approval-driven mode. Ordinary spec publication, imported specs, and approvals recorded before the mode was enabled have no automatic delivery receipt. They keep their existing inspection and explicit delivery paths.

The operator sees the intended delivery target alongside the proposal. Project policy supplies the authority to advance that branch. The approval authorizes planning against the particular reviewed intent under that policy. Publication, a pending request, and an active batch all check that the recorded delivery authorization still applies. If it is removed or points to a different target, record the reason and preserve the original target. Any new approval for a different target must show that target to the operator. Existing publication fencing governs an effect that already won its reservation.

## What the operator reviews

The Interpreter produces two representations of the same intent:

- A Markdown spec describing the desired behavior and constraints.
- A structured list of obligations. Each has a stable ID, a scope, and an observable criterion. These are the criteria the planner must account for. They carry no implementation decomposition, provider choices, or queue entries.

Use the existing provider-neutral result contract. A new interview definition revision can require a structured obligations reference alongside the draft when the Interpreter proposes an approval-driven delivery. For the first implementation, encode a versioned JSON object in that reference. An example decoded payload is:

```json
{
  "version": 1,
  "obligations": [
    {
      "id": "help-usage",
      "scope": "command-line interface",
      "criterion": "Running the executable with --help prints its usage and exits successfully."
    }
  ]
}
```

Validate the payload before offering approval. Require a supported version, a nonempty list for automatic delivery, unique valid IDs, and nonblank scope and criterion fields. The Interpreter should ask for clarification when it cannot identify a testable criterion from the intent. A malformed proposal leaves an inspectable error and can be retried. The browser and CLI show the same criteria, including additions, edits, and removals when revising a spec. A reviewer can request changes to either representation.

Retain the existing obligation identity on a new revision when the criterion and scope still apply. The new proposal explicitly lists the obligations for its revision, including retained ones. Previous assessments remain applicable only under the existing identity, fingerprint, and exact-source rules. Approval does not assert that a criterion is already satisfied.

## Approval and publication

The reviewable subject is one package consisting of the exact Markdown, the canonical obligations object, and the delivery authorization shown in the proposal. Use a versioned digest of that package as the draft revision submitted with approval. Reuse the visit sequence and operation ID checks. The browser submits the digest of the package it displayed. The CLI exposes the criteria, target, and digest through the interview snapshot and approves that same digest. Changes to a criterion or delivery target invalidate a stale approval even when the Markdown matches.

Publish through the existing interview publication effect. In one Telos transaction, write:

| Record | Content |
| --- | --- |
| Published spec revision | The exact approved Markdown, pinned to its spec ID and revision. |
| Obligation definitions | Every criterion approved with this revision, in the existing obligation model. |
| Delivery admission | Project, published spec ref, proposal digest, approval operation, authorized target, and a stable admission identity and order. |
| Publication receipt | The original operation and references needed to recover all of the above. |

The current obligation store and spec store use separate databases. Put the canonical obligation rows and the admission in the same transaction boundary as spec publication for this path. Preserve the existing obligation inspection and assessment commands and migrate existing records with restart-safe semantics. The atomic transaction is the boundary that makes a complete approved revision visible to actualization. A crash or target-revision conflict cannot publish a partially admitted revision.

Recover a publication receipt using the original operation after a restart or lost response. Replaying a committed operation returns the same spec revision and delivery admission. A new operation with a stale visit or spec base fails. Existing in-flight interviews continue under their pinned definition and approval rules. Enabling the new project mode never retroactively authorizes their drafts.

## Planning and delivery

The controller plans from durable delivery admissions, even if it missed the publication event. The admission identifies the exact spec revision to plan. At dispatch, resolve the current delivery branch tip and evaluate that revision's approved obligations against it. An unknown criterion can yield a verification item. A satisfied set closes the admission with an observable result. A planner disposition that records a blocker stays visible and does not manufacture satisfaction.

Reuse the existing actualization batch for planner validation, Work materialization, prerequisite handling, bounded parallel execution, and combined test and review. Use the existing Git publication gate for the verified candidate. Record the resulting commit and obligation assessments against that exact source. Delivery requires no separate Work acceptance click. The existing Work acceptance record remains available when a project uses it.

| Situation | Controller behavior |
| --- | --- |
| Restart or duplicate publication receipt | Recover the same admission and batch. Dispatch is keyed to the durable admission and planned source snapshot. Work creation and launch retain their existing replay guarantees. |
| Multiple approved specs for the same branch | Keep pending admissions in publication order and run one batch against a target at a time. Work inside the batch can run concurrently. Interviews and approvals can continue while delivery runs. |
| A newer revision of the same spec is approved | Supersede an older pending admission. Fence in-progress work through the existing cancellation and publication reservation rules. If the older effect already won its reservation, reconcile that effect and start the newer admission from the resulting target. |
| External target movement, failed verification, or a terminal planner error | Preserve the actual target and retained evidence. Show the admission and workflow reason. The same terminal request does not launch repeatedly. Other eligible admissions can progress once the target is free. |
| Later delivery changes the branch tip | Earlier assessments stay bound to the commits they verified. A completed admission does not reopen just because another delivery changed the tip. Future approved revisions use the current target. |

## Operator feedback

Show the next observable state on the published spec or interview result. Suggested states are **Queued for planning**, **Planning**, **Implementing**, **Verifying**, **Delivered**, and **Blocked**. Show the destination branch before approval and link the exact resulting commit after delivery. Use existing state and receipts for these displays. A pending admission needs to remain visible when the controller is stopped. The CLI exposes the same admission ID, spec revision, next state, and blocker.

## Acceptance

1. **Start from intent.** In a fresh Git project, set delivery policy once and start the controller. Submit a brief, answer one interview round, and approve the proposal. The fixture derives at least two independent Work items and one dependent item. Observe actual overlap for the independent work, the dependency enforced, combined verification, and the authorized branch advanced. The operator issues no obligation, Work, queue, or per-stage commands.
2. **Approve exactly what was shown.** Keep the Markdown identical and change a criterion, then try approving the old digest. Try an old sequence from another tab and a changed delivery target. Preserve the newer draft in each case.
3. **Restart at the handoff.** Interrupt before publication commits, after it commits but before the effect receipt, and after admission but before planning. Replay reaches one spec revision, one complete obligation set, one admission, and one batch. No partial revision becomes eligible.
4. **Approve a second brief and revise the first.** Approve work while the controller is already delivering a batch, then approve a newer revision of the first spec. Pending admissions survive restart. The controller orders batches on the same target, fences superseded work, and verifies each batch against its actual target commit.
5. **Observe exceptions.** Exercise invalid criteria, revoked authorization, conflicting target movement, a test failure, and a proposal whose criteria already hold. Each produces a traceable state. A blocked or failed batch does not advance the delivery branch.
6. **Preserve existing paths.** Verify that an existing single-spec setup with manually defined obligations still delivers, an ordinary publication can remain spec-only, and a new project with delivery disabled can finish an interview without creating an admission.

Run the fresh-project case first with a deterministic provider fixture on real Git and controller state. Then run one live brief through a supported provider and record the actual planning, test, review, and delivery receipts.
