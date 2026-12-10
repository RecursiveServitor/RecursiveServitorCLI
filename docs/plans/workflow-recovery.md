# Retry and recovery for workflow nodes

**Status** · Retry, recovery dispatch, provider selection, and operator evidence are implemented.

Every failed execution node offers **Retry**. When Servitor cannot establish what an attempt accomplished, it automatically dispatches a recovery executor. The controller and canvas use the same contracts for bundled workflows and project-defined workflows, including renamed copies of bundled artifacts.

## Failure and retry

The controller classifies an attempt using its invocation record, result contract, workspace, and effect receipts. Process exit and result validity describe the invocation. The disposition also accounts for changes that may have occurred before the invocation stopped.

| Recorded disposition | Controller and canvas behavior |
| --- | --- |
| Failed, safe to retry | Show the reason and **Retry**. A retry uses the workflow's existing attempt policy, inputs, and authority. |
| Outcome unclear | Record the uncertainty and queue one recovery investigation for the failed attempt. Show **Investigating** while it is queued or active. Keep **Retry** visible and explain when investigation must finish before the original action can run. |
| Failed or blocked recovery | Show the evidence already collected and the concrete blocker. **Retry** queues another investigation. If the workflow opens an operator decision, show it on the owning node. |
| Workflow decision or business outcome | Follow the declared transition or decision request. For example, a valid review that requests changes leads to revision. |
| Historical or superseded failure | Retain the failure and its attempts in history. If the visit has advanced or its subject was superseded, show why replay is unavailable. |

Known pre-launch failures and failures of read-only operations can generally be retried directly once the previous invocation is settled. A timeout, lost receipt, or malformed result can require investigation if the provider had a writable workspace or an effect could have reached its destination. A workspace checkpoint and a reproducible status check can establish where to resume. Hold the conflicting workspace or effect scope until the original attempt is known to have stopped or is fenced from further writes. Independent work continues.

The logical node stays in place. Every retry gets a new attempt ID and links to the previous attempt. Retain the original visit, pinned workflow revision, task inputs, role instructions, and result contract. Retry uses the same workspace lineage and the baseline or validated checkpoint selected by the operation's retry policy. Preserve previous evidence before changing the workspace. A stage that runs again uses the existing provider selection and reassignment rules. A change to the work's subject or authorized scope uses a new workflow start or an existing workflow decision.

### One action from CLI and web

Expose the controller's action descriptor in the graph projection. It carries a stable node and action identity, the expected attempt and visit, and an availability reason where applicable. Add `workflow retry` and `POST /api/workflow/nodes/{id}/retry` as entry points to the same controller operation. Both supply the expected attempt, expected visit, and an operation ID and return the durable action receipt.

Persist the receipt and dispatch intent once against the expected node state. Replaying a request returns the original receipt. Competing clicks, multiple tabs, and concurrent controller ticks converge on one current action. A stale request returns the current state without replaying newer work. The scheduler claims queued recovery and retry attempts through the existing launch and settlement boundaries. Restart reconciles committed dispatch intents, including a start whose acknowledgement was lost.

## Recovery as a workflow capability

First reconcile using the operation's durable receipts and existing probes. Dispatch an executor if those checks leave the outcome unclear. Bind a recovery investigation to the exact failed attempt and hold its own durable dispatch identity. A failed investigation leaves a visible blocker. Bound automatic investigation to one dispatch per ambiguous attempt, with ordinary scheduler transport retries. Further investigations require an operator retry or an explicit bounded workflow policy. Recovery investigations use their own failure handling so a failed investigator does not spawn another investigator.

Recovery uses the provider adapter interface and the same structured result validation as other stages. Its task contains the original intent, pinned inputs and outcome contract, attempt and effect identifiers, relevant logs, and references it can inspect. Give the investigator read access to the relevant evidence and candidate snapshots through the workspace and evidence interfaces. It may produce a report and proposed result or checkpoint. Applying changes, moving refs, settling the original action, and issuing external effects remain operations of the controller under the original authority. If a provider cannot be given the declared recovery access, record the configuration or capability blocker.

Operations can declare their inspection inputs, optional recovery instructions, and the operations that can verify a proposed disposition. Custom workflows can declare these for their own stages through the same stage policy mechanism. An operation with no specific recovery declarations still gets an investigation of the common evidence and can request an operator decision. Its automatically applicable findings are limited to what the controller can verify. Give bundled Git and external-effect operations adapters to their existing observation, receipt, and conditional replay contracts.

| Recovery finding | Controller action |
| --- | --- |
| Completed | Verify the exact subject, result contract, and supporting evidence. Record attributable recovery provenance and continue the pinned workflow once. When an effect is involved, verify it through its effect adapter or existing authorized confirmation path. |
| Safe to retry | Verify settled ownership and the retry preconditions. Offer **Retry**, or queue it if an existing workflow policy authorizes it. Recheck preconditions at execution. |
| Resume from a checkpoint | Verify and pin the checkpoint and dispatch the workflow's declared continuation if authorized. Record its link to the original attempt. |
| Decision needed | Publish a concrete question and available choices through the existing operator decision contract. Apply a response only to the same visit and exact subject. |
| Still unknown | Record what was checked, the remaining uncertainty, and any access or evidence that would unblock another investigation. |

A judgment can select among outcomes the workflow authorizes. Evidence assertions in model output alone cannot establish that an external effect happened or give permission to repeat it. For an effect retry, use the same logical effect ID and destination preconditions even though the executor attempt ID changes. If a Git destination already satisfies the recorded integration contract, reconcile the receipt and finish. If it is still at the expected tip, conditional replay can proceed. A divergent tip remains a conflict to report or route to a declared resolution.

## Project recovery provider

Add an optional `recovery.provider` to the project policy in `.servitor/workflows.json`.

```json
{
  "version": 1,
  "recovery": {
    "provider": "investigator"
  },
  "workflows": {
    "delivery": "builtin:telos-delivery"
  }
}
```

Resolve `investigator` through the same project-local and bundled provider lookup as other stages. The setting is project-wide across selected workflows and also works when `workflows` is omitted from a recovery-only config. In that case preserve the project’s existing implicit workflow selection. With the setting omitted, resolve the provider name `codex` through the same lookup. Validate the configured name using existing provider rules. If the selected adapter is unavailable or unable to run the investigation, keep the original workflow and evidence visible, report the exact blocker, and leave the attempt eligible for recovery after repair.

Pin the selected provider when committing each investigation’s dispatch intent. A change in the project config applies to new investigations, including an explicit retry of a failed investigation after repair. A queued or in-flight investigation retains its recorded provider. The original task's workflow, provider policy, and role instructions are independent of this selection.

## Canvas and migration

- Put **Retry** next to the failure on the node and in its details. Show the failure reason and, when needed, the reason an action is temporarily unavailable. Status and actions have accessible names and work in short and narrow viewports.
- Disable a submitted action immediately. Recover a dropped acknowledgement with the same operation ID. On acknowledgement, show the queued attempt from the receipt, even with a delayed graph refresh. Keep the node's position, selection, and composer text and attachment.
- Show investigative evidence and attempt history on the original node. Use the existing **Waiting for you** status, decision buttons, and composer attachment when recovery asks a question.
- Adapt existing delivery retry and effect recovery to the common controller contracts. Keep legacy planning-retry entry points as compatibility aliases to the same dispatch path. Preserve old links where the existing planning retry recorded a replacement workflow instance. Classify live reconciled attempts after upgrade. Historical terminal failures are read-only unless the current visit still permits an explicitly requested retry.

## Acceptance

1. Fail an ordinary stage, a child stage, and a controller operation before it can apply changes. Retry from CLI and canvas. Assert the same graph node, one new attempt per accepted action, unchanged pinned inputs and role instructions, and durable failure history. Repeat with a renamed copy and a separately authored project workflow.
2. Interrupt an attempt after a workspace write or after an external commit but before the receipt. Verify automatic investigation, independent workflow progress, evidence inspection, completion without replay when success is verified, and conditional retry when absence is verified. For a divergent target or unverifiable report, assert zero duplicate effects and a visible blocker or decision.
3. Exercise a custom stage's recovery instructions and structured result. Reject an investigator's claim that fails the original result contract or effect verification. Verify that a valid checkpoint resumes the pinned continuation and that button and text responses target the exact recovery request.
4. Configure a project-local recovery alias and use it in both bundled and renamed workflows. Override the fixture's original stage provider separately. Restart mid-investigation, then change the configured provider and retry a failed investigation. Verify selection history, no change to the original task binding, and actionable behavior for a missing provider.
5. Double-click Retry, submit concurrently from two clients, lose the acknowledgement, and restart before and after the scheduler claims the work. Verify one dispatch and one transition. Check keyboard access, delayed refresh, and a short viewport with unsent composer text. Verify that failing the investigator does not start a recursive recovery chain.

See the [project workflow spec](project-workflows.md) and [runtime and effect contracts](../servitor.md).
