# Servitor controller

Servitor tracks a control action for each configured Workflow visit. The
workflow definition controls which transitions are legal. The project policy
maps executor outcomes to those transitions. Serve a project from its checkout
with `recursive-servitor servitor run --policy PATH`, or inspect a single
reconciliation step with `recursive-servitor servitor step --policy PATH`.
The commands serialize by project. `pause` holds new launches and Git
publication while existing outcomes can still be recorded and applied.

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

Scheduled stages use the action UUID as their launch key. `run show RUN_ID`
returns the run state and, on structured success, the result, producing attempt
ID and actual provider. A repeated visit with the same pinned work and a
candidate produced by an earlier execution of that stage requests continuation
of that attempt. Both fresh and resumed sessions receive the full current
request, including outcome mappings, required references, and review findings.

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
recursive-servitor servitor status
recursive-servitor servitor action list --instance delivery-42
recursive-servitor servitor action show ACTION_ID
recursive-servitor servitor action history ACTION_ID
recursive-servitor servitor event list --after CURSOR
```

Inspection emits JSON lines and works while the controller runs. Events are
committed with their state changes. External observers can consume them by
cursor. Hook execution can be added as a separate consumer. State and local
run artifacts live under RSCLI's state directory.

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

Configure the provider once in `.recursive-servitor/workspace.json` in the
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
recursive-servitor workspace open < handoff.json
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
immutable `refs/tags/rscli/candidates/` tag locally and, when configured,
on the remote. These tags survive task cleanup so historical reviews can
resolve their candidate. The existing Git publication stage fast-forwards
the exact approved revision.

On Telos acceptance or supersession, Servitor records removal intent, waits
for outstanding use, then removes the task worktree, private ref, and configured
remote task branch. Other workflow instances can remain active. Cleanup
preserves foreign paths, unpublished edits, ignored local files, and commits
without a retained local branch or tag. `servitor workspace list` shows the
owner, last checkpoint, and any cleanup blocker. Resolve the blocker and run
the controller again. If only remote deletion failed, retry continues after
the completed local cleanup.
