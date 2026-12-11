# Project workflows, subscriptions, and operator decisions

**Status** · Project workflow selection, publication subscriptions, and general-purpose operator decisions are implemented. The bundled delivery artifact and a renamed copy both start from the publication subscription engine and use the same delivery operations. The existing approval-driven interview issues the delivery grant. Previously recorded admission histories and single-spec projects retain their compatibility paths.

A project selects workflows. Servitor ships defaults for starting from a brief and delivering an approved spec. A project can copy those defaults, change their policy, and select the copies. The controller and canvas use the same definitions, operations, events, and decision requests for bundled and project workflows.

The reference case is a project that copies the default delivery workflow, renames it, and changes only its review provider. Approving a brief from the canvas should still produce the same kind of spec, Work, evidence, and delivery receipt. The configured reviewer should run. Neither the controller nor the canvas should need the original workflow name.

## Project selection

Use `.servitor/workflows.json` to select the workflows installed for automatic starts in the project and designate the entry point for a new brief. A workflow entry points to a bundled artifact or a project-relative file. The registry gives each selection a stable ID for ties to subscriptions, starts, and history.

```json
{
  "version": 1,
  "entry_points": {
    "brief": "interview"
  },
  "workflows": {
    "interview": "builtin:telos-interview",
    "delivery": ".servitor/workflows/delivery.json"
  }
}
```

A workflow artifact supplies its state graph, stage policy, subscriptions, and declared inputs and results. Its child definitions and policies ship with it or reference separately resolvable artifacts. The bundled source is the same artifact a project copies. Providers, branch targets, plan limits, approval rules, and child selection belong to that artifact's policy. Provider names continue to resolve through the project's existing adapter lookup.

Resolve and validate the selection before activating it. Resolve project-relative paths from the project root. Pin the effective definition, policy, and dependency revisions for each workflow instance. A change to a selected file applies to future starts. A live instance, resumed visit, or retry of the same start retains its recorded version. Project authority to make a new effect remains subject to revocation.

Projects can run several subscriptions to the same event, including different configured copies of the same workflow. The entry point is used only when the operator chooses to start a brief. Workflow starts can also use the existing explicit CLI path.

## Publication and subscription

Extend the component that owns a published fact to record a corresponding event. The first event is `telos.spec.published`. Telos appends it in the transaction that commits the spec revision and any obligation definitions included in that publication. The event exists whether publication came through an interview, another workflow, or the CLI.

| Publication event field | Meaning |
| --- | --- |
| `id`, `sequence`, `project` | Stable event ID and durable replay order within the project. |
| `type`, `version` | Published fact and payload schema version. |
| `subject` | Exact published spec revision ref. |
| `publication` | Publication operation or receipt. It associates a replay with the event it originally recorded. |
| `origin` | Producing workflow instance and visit when available. |
| `approval`, `criteria` | Optional approval receipt and pinned approved criteria refs. CLI publication without an approval leaves those fields absent. |

A subscription declares the event type and version, predicates over the event fields, and bindings from event fields to workflow inputs. It has a stable ID within its workflow selection. A delivery subscription matches published revisions carrying the approvals and criteria its policy requires. A documentation workflow can subscribe to every published revision. Predicates and input bindings use the recorded event fields, including the exact revision of the subject.

The default delivery artifact declares a subscription of this shape. Validate the required fields and input types against the declared event version when selecting the workflow.

```json
{
  "id": "approved-spec",
  "event": "telos.spec.published",
  "version": 1,
  "require": ["approval", "criteria"],
  "inputs": {
    "spec": "subject",
    "approval": "approval",
    "obligations": "criteria"
  }
}
```

### Replay and activation

- Each activation records its starting event frontier and binds the validated workflow revision. An unchanged selection on restart resumes from its durable position. A newly enabled subscription starts with events after its activation frontier. Applying it to history requires an explicit replay range.
- The controller records a disposition for each event and subscription pair it examines. A match creates durable start intent keyed by the project, workflow selection, subscription, and event. Redelivery of that event returns the original intent and instance. It cannot bind an existing start to a different revision or inputs.
- The event store and Workflow store can remain separate. Use the existing stable instance identity and reconcile after either write. A crash after publication, after recording start intent, or after creating the instance must converge on one event and one instance per matching subscription.
- A changed subscription revision takes effect after its new activation frontier. Events at or before that frontier retain the prior revision. Pin the subscription revision used for each matching event and retain that provenance after the selection changes. Unmatched, invalid, blocked, and started outcomes remain inspectable. A failing start leaves that subscription outcome retryable according to its policy and allows other subscriptions and events to progress.
- A subscription receives a published fact. The publication receipt and project policy define what it is authorized to do with that fact. When delivery requires approval for a particular target, include that target in the content presented for approval and check the recorded target again before publication. Require a fresh decision for a changed target.

The canvas can draw a connection from the spec revision through the triggering event to each resulting workflow. A committed publication with pending dispatch remains visible while the controller is stopped.

## Reusable workflow operations

Use the existing Workflow state, child, handoff, queue, evidence, and effect contracts where they apply. Expose domain operations through the same stage policy mechanism to bundled and project workflows.

| Operation | Inputs and durable result |
| --- | --- |
| Publish a spec revision | Reviewed or explicitly authorized content, criteria, revision precondition, and operation identity. Result is the exact spec ref and publication event. |
| Validate and expand a plan | Pinned spec, gap projection at a commit, and structured plan. Result is a validated manifest with Work and child identities. Validate coverage, references, and the dependency graph before creating Work. |
| Create, activate, and join child work | Manifest, prerequisites, resource constraints, and configured concurrency ceiling. Record Work and child starts with stable identities. Continue eligible independent work and expose failed prerequisites. A waiting parent consumes no executor. |
| Assemble a candidate | Pinned base and joined child candidate receipts. Result is the immutable combined candidate or an inspectable conflict. |
| Verify and publish a candidate | Exact candidate, work and criteria bindings, tests and review evidence, and authorized target and expected tip. Reuse conditional publication and recovery. Result is the resulting ref and commit or a conflict without target movement. |
| Record obligation assessments | Applicable obligation revisions, delivered commit, and verification evidence. Result is an assessment against the exact subject. Recover an interrupted recording without repeating publication. |

Each operation declares its input and result types, authority checks, preconditions, and retry semantics. A stage may use a project provider for judgment and a separate operation for effects. Permission to propose actions through a provider does not grant permission to apply them. The controller dispatches by the declared operation and visits advance using their declared outcomes.

The default delivery policy composes those operations. It preserves publication order for requests sharing one target, starts independent Work within a batch concurrently, verifies the assembled candidate before publication, and records the delivered commit and its assessments. Superseding a revision and retrying planning are policies backed by the same durable inputs and reservation rules available to copies. A retry creates a traceable replacement under the original pinned workflow and scope. A changed subject, target, or authorization requires a new eligible start or decision according to the policy.

## Operator decisions

A workflow stage can wait for an operator by publishing a decision request. The request names the visible node that owns it, the prompt, the exact reviewable subject when applicable, and the responses the visit accepts. Responses may be button choices, free text, or a choice with text. Each choice can declare text as optional or required and maps to a transition or result defined by the workflow.

| Request field | Meaning |
| --- | --- |
| `id`, `instance`, `visit` | Stable request ID and the exact instance sequence that can accept it. |
| `node`, `prompt`, `subject` | Canvas origin, operator-facing question, and immutable subject ref or digest when the decision applies to a particular revision. |
| `choices` | Stable choice IDs, labels, and per-choice text requirements. The display label does not carry execution semantics. |
| `text` | Text prompt or field label when the request accepts an answer. |
| `status`, `resolution` | Open, resolved, or closed with a reason. A resolution retains the selected choice, submitted text, attributed actor, and operation receipt. |

One open request is associated with a decision visit. Workflows with several parallel decisions can expose them on separate visits or child nodes. A wait keeps its request visible until a response or workflow transition closes it. A fresh request for a revised subject has a new ID and never inherits an earlier approval.

The CLI and browser submit the same intent through the controller or Workflow API. The request includes the decision ID, expected visit, subject token when applicable, and a client-generated operation ID. The server validates the project, operator authority, open request, allowed response, and subject before applying the transition. Persist the resolution and transition together in Workflow. Replaying the same operation returns the original receipt. Competing responses settle once and return the recorded outcome or conflict to the other client. Stale input remains available to the operator and is never applied to a newer request.

Expose open requests and their closed history through `workflow decision list` and `workflow decision show`. Use `workflow decision respond` and `POST /api/decisions/{id}/response` for the write. A successful response returns the decision receipt and resulting visit. A stale visit or conflicting response returns a conflict with the current request status, so the canvas can refresh without discarding the draft.

## Project canvas

The canvas renders a project graph and the facts that give its nodes meaning. Workflows provide titles, links, status, outputs, and open decision requests using the common graph contract. Existing Telos-specific document and evidence views can render their content through those references. Workflow names do not choose which actions are available.

- Mark every node with an open decision as **Waiting for you** using visible text and an accessible name. The operator can find all open requests in Activity and navigate from a request to its owning node and exact subject. Several requests can be visible at once.
- Open or attach a request from any node with a pending decision. Support a drag to the composer and a keyboard-accessible **Attach decision** button. Selecting or inspecting a node by itself leaves the composer destination and draft intact.
- Keep the composer present on the canvas. Show the attached request as a removable chip that opens the requesting node's details. Show the request's question and whether the composer is sending an answer or recording a choice with text. A button-only decision can be attached for inspection, and its choices remain usable without typing.
- Put approval and other subject-specific choices alongside the exact draft or candidate they act on. When a choice requires text, route that choice into the same composer with its destination visible. The server supplies the allowed actions and validates submissions.
- Scope drafts by project and destination. Switching to a decision restores its draft and preserves the previous destination's text. Detaching preserves drafts. Keep the existing behavior for attaching a spec to start a revision, including carrying the text already typed into that revision. New requests never steal focus or divert text. A resolved or superseded selection shows why it is closed and keeps unsent text available for manual reuse.
- Disable the submitted action while in flight. Recover a dropped response with the same operation ID. Release the submit lock on acknowledgement even if graph refresh is delayed. Fit the composer and details on short and narrow viewports and keep all decision actions reachable by keyboard. Respect reduced motion.

The browser uses the existing project identity and same-origin write checks. It submits decisions and displays receipts. The durable decision and transition stay in the workflow when a tab closes or the web server restarts.

## Migration and delivery order

1. **Generalize the start.** Add durable publication events, project workflow selection, and subscription reconciliation. Start a custom fixture from the exact published revision. Route new delivery starts for opted-in projects through the same subscription path, initially retaining the existing delivery operations. Preserve existing approval authority and the single-target delivery fence.
2. **Generalize the decisions.** Add the Workflow decision record, CLI, web API, graph projection, and composer attachment. Move new interview questions, requests for changes, and approvals onto this contract. Exercise it with a custom workflow that requests a decision on a Git candidate.
3. **Move the delivery policy into the bundled artifact.** Bind plan expansion, child activation, assembly, publication, and evidence to reusable operations. Replace branches on the built-in definition name with declarative policy. Run the approved-spec fixture against the bundled artifact and a renamed copy with the same expectations.

Continue reading existing projects' `.servitor/actualization.json` during migration. Translate its provider fields and limits into the equivalent bundled policy for new starts when no explicit delivery workflow is selected. An explicit selection takes ownership of that delivery path. Never activate both the legacy admission start and the subscription start for the same publication and target. Keep in-flight batches and interviews on their pinned contracts. Do not replay old publications into newly selected subscriptions automatically. Read old receipts through the existing CLI and canvas views.

## Acceptance

1. Publish one spec with approved criteria. Start exactly one instance per matching subscription, including a renamed copy of delivery and a second subscriber of a different workflow. Verify the review adapter follows the copied policy. Publish a spec directly through the CLI and show that a broadly scoped subscriber starts while the approval-specific delivery subscription does not.
2. Interrupt before publication commits, after it commits but before the subscriber sees it, and after the target workflow is created but before its acknowledgement. Resume each case. Assert a single publication event and a single start per subscriber. Change the selected workflow during an existing run and verify both pinned execution and prospective activation.
3. Have a custom workflow request a button decision and another request a text response. Verify both nodes are marked independently. Attach by drag and keyboard, switch and detach with unsent text, inspect the subject, and confirm the submitted response lands at the displayed destination. Cover a short mobile viewport, a dropped acknowledgement, and a delayed refresh.
4. Respond from two tabs, replay the successful response, and try a stale request after a subject revision. Verify one transition, durable provenance, preserved unsent text, and continued access to the newer request.
5. Run deterministic bundled and renamed delivery fixtures with two independent items and one dependent item. Verify overlap, enforced dependencies, combined candidate evidence, publication fencing, durable assessments, and recovery after interruption. Remove delivery authorization, move the target externally, and reject combined verification in separate runs. Each leaves a visible reason and preserves the branch tip.
6. Exercise a legacy single-spec project, an approval-driven project with a live batch, and an explicitly migrated project. Verify that existing runs resume and no publication queues two deliveries for the same target during cutover.

See the [intent-to-delivery spec](intent-to-delivery.md), [workflow controller contracts](../servitor.md), and [project canvas guide](../telos-interview-web.md) for the existing behavior this design carries forward.

The [Telos composer trigger spec](telos-composer-workflows.md) extends project workflow selection with an operator-facing workflow picker and a shared targeted start for bundled and custom workflows.
