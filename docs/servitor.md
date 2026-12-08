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
      "executor": "/absolute/path/to/implement",
      "provider": "worker",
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
provider is recorded with the queue item and execution. The configured
executable is the local adapter for that stage.

Adapters read one JSON request from stdin and write one JSON result to stdout.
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
candidate. The publication stage updates the configured local ref.

Queue submissions replay by key, and queue claims replay by the action's
token. The local runner records the launch request and uses a durable start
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
