# Servitor controller

Servitor tracks a control action for each configured Workflow visit. The
workflow definition controls which transitions are legal. The project policy
maps executor outcomes to those transitions. Serve a project from its checkout
with `servitor run --policy PATH`, or inspect a single
reconciliation step with `servitor step --policy PATH`.
The commands serialize by project. `pause` holds new launches and Git
publication while existing outcomes can still be recorded and applied.

Use `servitor run` without `--policy` for the bundled Telos workflows. The controller resumes eligible visits and reconciles unfinished actions from durable state. An open Telos Work record needs a workflow or dispatcher to execute it. For the bundled delivery loop, see [actualization setup and recovery](actualization.md).

## Drain and stop the controller

Run `servitor drain` from the project checkout. It pauses new dispatches and publication, waits for jobs the controller already handed off, and reconciles their results before the controller exits. A job already queued with the scheduler counts as in flight. Jobs scheduled independently of this controller have their own lifecycle.

Drain requires the controller process to have been started with a version that supports it. If that controller has already stopped, the drain command reconciles its outstanding work itself. The pause survives shutdown. Run `servitor resume` before restarting `servitor run` to continue dispatching.

The Telos canvas header shows when dispatch is paused or draining. Its **Pause**
and **Resume** buttons update the same project setting as the CLI. Resume becomes
available in the canvas when an active drain finishes.

Press Ctrl+C to stop waiting without discarding the drain request. A running controller continues draining. Run `servitor drain` again to continue waiting or take over reconciliation. Use `servitor resume` to cancel the drain and reopen dispatch. An ambiguous scheduler submission can keep the drain pending until the run settles.

## Policy and executor contract

Supply a local JSON file. The policy is copied into the controller database
when the instance first advances under Servitor. Executor paths resolve from
the controller's working directory and are pinned with their file digest.
Start the controller in the checkout the executors should use.

```json
{
  "definition": "delivery",
  "states": {
    "implementing": {
      "provider": "codex",
      "tags": ["worker"],
      "outcomes": {"ok": "submit_candidate", "failed": "worker_failed"}
    },
    "reviewing": {
      "executor": "/absolute/path/to/review",
      "provider": "reviewer",
      "outcomes": {"ok": "approve", "rejected": "request_changes"}
    },
    "integrating": {
      "publish_ref": "refs/heads/delivered",
      "outcomes": {"integrated": "record_integration"}
    }
  }
}
```

Add an entry for each visit Servitor should handle. A caller can advance
unconfigured visits through the Workflow CLI. A null outcome mapping records
an outcome for the visit and leaves the next transition to the caller. The
provider selects a scheduler adapter for a stage configured with `provider` alone.
An explicit `executor` selects the local executable protocol. Optional `tags`
and `prerequisites` arrays are passed through to the Workflow handoff and
queue item. A pending prerequisite delays the claim.

Scheduled stages use their launch ID as the launch key. The first launch
uses the action UUID. `run show RUN_ID`
returns the run state and, on structured success, the result, producing attempt
ID and actual provider. A repeated visit with the same pinned work and a
candidate produced by an earlier execution of that stage requests continuation
of that attempt. Both fresh and resumed sessions receive the full current
request, including outcome mappings, required references, and review findings.

For a scheduled visit, Servitor passes the scheduler a provider-neutral result contract mapping each outcome to its required executor-supplied refs. Providers receive its file path in `SERVITOR_RESULT_CONTRACT`. The Codex adapter supplies an `--output-schema`, and the Copilot adapter supplies the same schema through the SDK's `responseSchema`. Each outcome has its own required refs and permits extra key/value references. Both adapters convert the accepted answer back to the standard outcome and refs object in `$SERVITOR_RESULT_FILE`. Other providers can continue returning that object directly. For `schedule --result-json` without a contract, Copilot extracts the final assistant answer from the CLI's JSONL stream and validates the generic result shape.

Local adapters read one JSON request from stdin and write one JSON result to stdout.
Use stderr for logs. The request includes the visit, sequence, launch ID,
references from Workflow history, and the resolved Telos work revision when
a `work` reference is available. For example, a reviewer can return:

```json
{"outcome":"rejected","refs":{"candidate":"COMMIT_ID","findings":"REPORT_REF"}}
```

The next implementation request includes the findings, candidate and pinned
work definition. A report that requests retry or review changes still
completes its queue item. For visits with a Telos work revision, Servitor
records the execution and an evidence reference to the durable result. Telos
acceptance remains an explicit decision.

### Roles from tags

Attach task tags with repeatable `--tag` options on `telos work create` or `telos work revise`.
A revision inherits the previous tags when these options are omitted.
Use `--clear-tags` to remove them. Stage `tags` are the activity's tags.

An optional top-level `role_bindings` policy entry selects an ordered role bundle.
For example:

```json
{
  "role_bindings": {
    "common": ["roles/common.md"],
    "rules": [
      {"scope": "activity", "all": ["reviewer"], "files": ["roles/reviewer.md"]},
      {"scope": "task", "all": ["backend"], "files": ["roles/worker.md"]}
    ]
  }
}
```

The first matching activity rule wins. If none matches, the first matching
task rule applies. A rule requires all its tags. Servitor prepends common
files and pins the exact bytes during preparation. A missing selected file
blocks before launch. The scheduled prompt starts with the pinned role text
and stable project-relative labels. Stage instructions, the work request,
and run-specific metadata follow. Local executors receive ordered entries
in `roles` with `path`, `sha256` and `base64` fields.

Use `servitor action show ACTION_ID` to inspect `data.role_binding` and its
digest. Resume preserves the pin. A later visit resolves its own roles, and
provider session reuse requires a matching role bundle and provider.

### Reassign a pinned activity

Use the current `data.launch_id` from the action record. For a scheduled run
already in flight, pause the controller and stop the outgoing run first.
A claimed activity awaiting launch or one with a failed scheduled run can be reassigned
directly. A local executor can be reassigned before launch or after a durable
executor error. An uncertain local outcome remains blocked for inspection.

```sh
servitor action reassign ACTION_ID --expected-launch LAUNCH_ID --provider copilot
```

For a local activity, use `--executor PATH` instead of `--provider`. Omit
both to keep the current adapter or executable. Resume the controller if
paused. The original activity and Work stay in place. The controller fences
the outgoing launch, transfers the queue claim to the new launch, and
supplies the same pinned role bundle. Repeating the request with the same
expected launch and inputs returns the same replacement launch ID.

## Workflow Retry and recovery

A failed controller action appears with **Retry** on its workflow node and in its details. Use `servitor workflow retry --id ACTION --expected VISIT --attempt ATTEMPT --operation-id UUID` to submit the same action from the CLI. Read the current action and attempt from `servitor telos graph`. Reuse the operation ID if acknowledgement is lost. A retry preserves the workflow visit, pinned inputs, and role instructions. Its new attempt links to the old one.

Servitor queues an investigation when an invocation or external effect may have completed without a usable result. The investigator inspects the recorded inputs, result or logs, and available workspace evidence. A failed investigation leaves the original node in place with a reason and a retry action. If an investigator requests operator evidence, the response starts a new investigation of the same original attempt. Respond from the canvas or through `workflow decision respond`. A workflow can also declare choices that advance a visit.

Select the recovery provider for the whole project with `recovery.provider` in `.servitor/workflows.json`. A file containing just `{"version":1,"recovery":{"provider":"investigator"}}` is valid. Adapter names follow the usual lookup rules and the default name is `codex`. The selection is pinned when each investigation is queued. A project adapter used for recovery receives `SERVITOR_RECOVERY=1` and runs in an evidence directory. It must honor the inspection-only contract. The bundled Codex adapter runs recovery with a read-only sandbox. The bundled Copilot adapter provides inline evidence and uses a tool allowlist with no tools for recovery.

Each executor stage can declare a `recovery` object in its policy.

| Field | Behavior |
| --- | --- |
| `read_only` | A settled failed invocation without a managed writable workspace can be retried directly. The bundled adapters restrict tool access for this stage. |
| `instructions` | Adds inspection instructions to the recovery request. |
| `verify` | Pins a project executable. Servitor invokes it with `verify` and a JSON request containing the finding, pinned refs, original attempt, and available checkpoint. |
| `resume` | Allows automatic continuation when the verifier confirms the exact recorded workspace checkpoint. |
| `decision` | Supplies the normal decision choices and target transitions for an investigator's question. Without a declared decision, the operator can provide evidence for another investigation. |

A verifier returns `{"verified":"completed","result":{"outcome":"ok","refs":{}}}`, `{"verified":"retry"}`, or `{"verified":"resume","checkpoint":"REV"}` after checking the evidence. Servitor checks the original result contract and matching workspace checkpoint before applying a finding. Git and external effects use their existing observation and conditional application contracts. The investigator's report remains visible on the action.

## Integration and recovery

The built-in publication stage fast-forwards an existing local branch with
no checkout. It requires test and review evidence for the candidate, records
the expected target commit, and uses Git's compare-and-swap ref update. A
retry recognizes a candidate already contained in the target. A divergent
target blocks the action so the project can prepare and review a new
candidate. Before publication Servitor reserves the Workflow visit for the configured
transition. Cancellation can win before the reservation. Once reserved, the
publication and its receipt can finish across a controller restart. A failed
Git precondition releases the reservation so an operator can retry or retest.
An integration retry for the same candidate retains its original test and
review evidence.

Queue submissions replay by key, and queue claims replay by the action's
token. A superseded dispatch withdraws its pending item or closes its own claim and cancels any open Telos execution. Preparation failures are recorded against their visit and independent work continues. The local runner records the launch request and uses a durable start
marker to fence executor entry. If the executor has entered and dies without
publishing a result, Servitor reports the uncertain launch as blocked. It
keeps the original attempt available for inspection. Use the existing queue
override and Workflow operations for operator recovery of abandoned work.
The runner is a detached local process. Deploy a service with executor
lifetime in mind when configuring how its process group is stopped.

## Inspection

```sh
servitor status
servitor action list --instance delivery-42
servitor action show ACTION_ID
servitor action history ACTION_ID
servitor event list --after CURSOR
```

Inspection emits JSON lines and works while the controller runs. Events are
committed with their state changes. External observers can consume them by
cursor. Hook execution can be added as a separate consumer. State and local
run artifacts live under ServitorCLI's state directory.

The [delivery workflow](delivery-workflow.json) defines the branches.
`prove tests/servitor.t` exercises a locally isolated delivery, including a
failed test, review rejection, pinned work handoff, Git publication, lost
receipt replay and foreground reconciliation.

See the [workflow examples](workflow-examples/README.md) for a project that used scheduled providers, a test command and a release command in the same workflow.

## Task workspaces

Each Telos task gets one workspace. A Git project defaults to a linked,
detached worktree. Other projects configure an executable provider. If the
provider is missing or fails, the action blocks before executor dispatch.
Visits without a task reference use the policy checkout.

Configure the provider once in `.servitor/workspace.json` in the
project root (the main checkout for linked Git worktrees). For example:

```json
{"provider":"git","options":{"remote":"origin"}}
```

Omit `options.remote` for local Git storage. Provider-specific options are
passed through to the executable. Relative executable paths containing a slash
resolve from the project root. Optional `source`, `source_ref` and
`revision_ref` configure initialization. The Git provider defaults to HEAD
on first open. Each task keeps its original provider settings across visits.
Move legacy workflow-level workspace settings into this project file before
starting new instances. Previously acquired tasks keep their stored settings.

The outgoing run and its tracked scheduled jobs drain before checkpoint.
Independent runs using the task directory serialize. An executor that queues
a child for the same workspace must return before that child can run. Join
ordinary subprocesses before returning. A missing executor receipt keeps
the workspace available for recovery.

The Git checkpoint snapshots working-tree contents, including new non-ignored
files, in a private ref while preserving the original checkout and index.
Git ignore rules apply to new files. Remote handoff transfers file contents;
staging layout, ignored files, and machine-local configuration stay on the
originating machine. Pushes use an expected remote ref value. An offline
remote delays handoff, and divergence is reported for operator resolution.
The acknowledged revision appears in `servitor workspace list`, in the action,
and as the `workspace_revision` reference on its Workflow transition.

A receiver with a clone of the same repository and access to the named remote
can materialize the receipt with the provider command below. Supply the same
Telos task ID and initial source along with the acknowledged revision.
A receiving project may set `revision_ref` to the Workflow reference carrying
that receipt. The caller coordinates host assignment so one controller owns
dispatch for the task at a time.

```sh
servitor workspace open < handoff.json
```

```json
{"task":"TASK_ID","source":"INITIAL_COMMIT","revision":"ACKNOWLEDGED_COMMIT"}
```

Providers implement `open`, `checkpoint`, and `remove`. Each reads one JSON
request on stdin and emits one JSON receipt on stdout. Open returns `cwd`,
checkpoint returns `revision`, and removal returns `{"state":"removed"}`.
Failures exit nonzero and report a reason on stderr.

### Candidate submission

When the worker returns an outcome mapped to `submit_candidate`, it can return
`{"outcome":"ok","refs":{}}`. The controller drains the writers and asks the
provider to checkpoint with an immutable `candidate_key` for this submission.
The provider must retain that exact revision and acknowledge the key before
Servitor records the candidate in the queue result, Telos evidence and
Workflow transition. A worker-supplied candidate must match that receipt.
For another workflow, the producing stage can set `candidate_transition`
to its submission edge. Testing and review continue to identify the candidate
they received. Their ordinary checkpoints leave the submitted revision pinned.

Git reuses HEAD when clean or snapshots working files in a private commit.
The worker's HEAD and staging layout are preserved. Each submission has an
immutable `refs/tags/servitor/candidates/` tag locally and, when configured,
on the remote. These tags survive task cleanup so historical reviews can
resolve their candidate. The existing Git publication stage fast-forwards
the exact approved revision.

On Telos acceptance or supersession, Servitor records removal intent, waits
for outstanding use, then removes the task worktree, private ref, and configured
remote task branch. Other workflow instances can remain active. Cleanup
preserves foreign paths, unpublished edits, and commits without a retained local
branch or tag. Git-ignored output inside the task checkout is discarded during
cleanup. Commit files that need to survive or save them at the project's artifact
location outside the task checkout. `servitor workspace list` shows the
owner, last checkpoint, and any cleanup blocker. The controller reports a
blocker when it first occurs or changes, and checks an unchanged blocker
again after one minute. Cleanup resumes once the blocker is resolved. If only
remote deletion failed, retry continues after the completed local cleanup.

## Decision evidence and applicability

`servitor decision list [--subject REV] [--work REF]` returns controller decisions about a candidate. The subject, applicable Work and spec revisions, latest spec revision observed at decision time, policy digest, executor identity, evidence ID and basis operations travel together. Findings and verdicts are in the action's durable result. For integration the basis identifies the specific test and review transitions. Historical actions without a decision row retain their original records. An optional `telos work accept --authority REF` records the caller's stated authority alongside the rationale. Authentication and grants belong to the host.

The built-in branch publisher admits the tested, reviewed candidate under the pinned Work revision. A spec revision published later does not change that scope. To admit a replacement or combined revision under revised Work, take the workflow's retest path with the new candidate and Work reference, test it and review it. The receipt includes the actual observed target revision when a replay finds the candidate already contained in the branch.

## External publication

A local stage can declare an inspectable effect. The adapter path is resolved from the policy checkout and its digest is pinned. For GitHub publication, copy the [bundled adapter](../effect-providers/github-release) into the project or supply its installed path. Configure a `published` outcome and carry the approved candidate on the incoming transition.

```json
{
  "effect": {"adapter": "./.servitor/publish", "target": "OWNER/REPOSITORY@v0.1.0"},
  "outcomes": {"published": "publish_release"}
}
```

The controller reserves the visit and records the operation ID, target, candidate, policy and precondition before applying the effect. Each invocation receives the same intent on stdin. The adapter implements two operations:

- `observe` reports `{"state":"absent"}` only if a conditional attempt is safe. `present` must include the exact target, candidate and a nonempty release reference. `conflict` identifies an incompatible destination. `unknown` means the outcome cannot be established.
- `apply` conditionally creates the requested result and returns a receipt in the same format. After interruption the controller observes again before attempting another write. The adapter must protect against races at the destination.

The GitHub adapter publishes a lightweight tag and fast-forwards main in one non-forced push, creates the release, then observes the tag and release. It needs Git credentials for the named repository and an authenticated GitHub CLI. A tag at a different revision or a draft occupying the release is a conflict. An inaccessible destination leaves the action blocked. The ability to inspect a release by tag assumes that the repository controls who may move that tag.

If observation is unknown and an operator has independently established success, `servitor effect confirm --id ACTION --target TARGET --candidate REV --release REF --authority REF --reason TEXT` records an attributed receipt. The target and revision must match the intent. Inspect the action for the observation, intent and receipt. After fixing destination access the ordinary controller can reconcile without manual confirmation. To retire a blocked intent, use `servitor effect abandon` with the same ID, target, candidate, authority and reason. The controller releases the reservation and leaves the visit available for a project-specific recovery transition. The disposition makes no claim that the external operation succeeded or failed.

## Child workflows and joins

For a project-specific planning loop, register each child at the parent visit that requested it. The caller supplies a stable child ID, pinned definition, expected terminal state, optional required terminal result refs (`--require NAME=VALUE`), and initial refs. Registration and instance creation share one Workflow transaction. Retrying the identical request recovers the child. A child ID cannot be rebound to a different parent, visit, definition, inputs or condition.

```sh
servitor workflow child start --id campaign --expected 1 --child engine \
  --definition delivery --revision 1 --until done --ref "work=$work"
servitor workflow child list --id campaign --expected 1
servitor workflow child join --id campaign --expected 1 --child engine \
  --operation-id assemble-1 --name assembled --ref "integrated=$revision"
```

List every registered child in the join (repeat `--child`). The caller decides when the plan is complete. A join checks exact membership and terminal conditions and advances the parent atomically. Its transition includes a `children` reference containing the terminal state, sequence and final transition refs of each child. Replaying a join returns the same receipt. A joined child names the consuming parent operation in `child list`. An unexpected terminal outcome is visible as failed. Independent requests may still start. If the parent leaves the visit by another edge, its child requests remain inspectable as closed; the caller can decide whether to reuse or cancel outstanding work.

Leave waiting visits unbound in the controller policy. No executor is allocated to wait for a child or an operator. An external operator response uses `workflow transition apply` with the original instance, expected sequence, stable operation ID and answer reference. A late answer cannot advance a newer round.

See the [ownership contract](ownership.md) for the distinction between workflow completion, Work acceptance and release publication.

## Project workflow entry points and publication subscriptions

Select project workflows in `.servitor/workflows.json`. A workflow artifact with a `composer.submitted` trigger appears in the canvas workflow picker. Set `entry_points.composer` to choose the initial selection and trigger. With no configured default, the composer starts the bundled interview through its declared trigger.

```json
{
  "version": 1,
  "entry_points": {"composer": {"selection": "intake", "trigger": "intake"}},
  "workflows": {"intake": ".servitor/workflows/intake.json"}
}
```

An artifact declares `version` 1, an `id`, a Workflow `definition` object, and the controller `policy` with its stage settings. A composer trigger declares the prompt, attachment support, and input bindings. The bundled interview binds `text` to `brief` and resolves revision inputs from the pinned spec. `servitor project composer` lists available triggers. Submissions are acknowledged when they enter the durable queue, including while dispatch is paused. A controller step creates the workflow from its pinned submission. Optional `subscriptions` start instances from durable events. Run a controller step after selecting a workflow to activate its subscriptions for future events.

Select `builtin:telos-interview` to use the [bundled interview artifact](../workflows/telos-interview.json) explicitly, or copy it to change its stages or provider. Existing `entry_points.brief` selections also set the composer default when no `entry_points.composer` is configured. The `servitor project brief` command continues to use `entry_points.brief`. See the [composer trigger contract](plans/telos-composer-workflows.md).

```json
{
  "subscriptions": [{
  "id": "published",
  "event": "telos.spec.published",
  "version": 1,
  "require": ["subject"],
  "inputs": {"spec": "subject"}
  }]
}
```

Inspect publications with `servitor telos event list` and subscription outcomes with `servitor project subscriptions`. A project workflow can publish a spec through the `builtin:telos-publish-spec` effect. Bind the effect's `inputs.body` and `inputs.title` to workflow refs for a new spec. For a revision, bind `inputs.body`, `inputs.spec_id`, and `inputs.base_revision`. The stage's incoming transition carries the pinned `candidate` and its `published` outcome receives the exact spec ref as `release`.

The [bundled delivery artifact](../workflows/telos-delivery.json) uses the same start mechanism. Its subscription binds the published spec revision and admission to the `telos.delivery` preparation operation. That operation checks the approval and target lane and supplies the source commit and gaps before the instance starts. The selected artifact supplies the parent and child definitions and stage policies. The subscription receipt links the publication to the batch even if the controller restarts between recording intent and acknowledging the start.

## Check a workflow before submission

```sh
servitor workflow check quality
servitor workflow check quality --probe auditing
servitor workflow check quality --probe auditing --refs-file fixture.json
```

Pass a selection from `.servitor/workflows.json` or a bundled workflow name such as
`builtin:telos-interview`. The check validates the workflow and child definitions,
policy stages, transition bindings, required reference names, and adapter availability.
It emits one JSON report and exits nonzero when a check fails.

The optional startup probe runs one local executor with a synthetic visit in a
disposable snapshot of a Git checkout. It requires Bubblewrap, Linux namespaces,
and Node.js. The probe includes tracked and unignored working files, uses isolated
Servitor state, and has no network access. A refs file can supply additional synthetic
inputs as a JSON object of string values.

The supported startup boundary is Servitor's Copilot SDK launcher. The probe
exercises its actual result-contract reader, then stops before importing the SDK
or launching Copilot. Each stage reports whether it was validated and whether its
startup was exercised. A probe that stops early or uses a different adapter path
reports that it did not reach the supported boundary.

## Workflow decisions

Set `decision` on a stage to request operator input. The stage waits without allocating an executor. The request can carry a `subject_ref`, `prompt_ref`, and `preview_ref` that resolve from the workflow's pinned refs.

```json
{
  "review": {
    "decision": {
      "prompt": "Approve the candidate or describe what should change.",
      "subject_ref": "candidate",
      "choices": [
        {"id": "approve", "label": "Approve", "edge": "accepted"},
        {"id": "change", "label": "Request changes", "edge": "revise",
         "text": "required", "text_ref": "feedback"}
      ]
    }
  }
}
```

When a transition expects the decision's subject as an output ref, set `bind_subject` on the choice to that ref name. The controller copies the pinned subject into the transition. Inspect the request ID, visit, and subject with `servitor workflow decision list --open`. Use `servitor workflow decision respond --id REQUEST --file PATH` with a JSON object containing `expected`, `choice`, and `operation_id`, plus `subject` and `text` where applicable. The canvas uses the same decision receipt.
