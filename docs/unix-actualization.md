# Unix actualization

The controller can turn explicitly admitted Telos obligations into a bounded planning request, a group of replayable Work items, and a verified integration receipt. Start with one published spec in an existing Git project. Define a stable obligation for each explicit criterion you want the loop to evaluate.

```sh
servitor telos obligation define --spec-id SPEC --revision 1 \
  --id cpu-metrics --scope instrumentation \
  --criterion 'The CLI reports CPU usage for completed jobs.'
servitor telos obligation list --spec-id SPEC --revision 1 --source COMMIT
servitor telos obligation assess --spec-id SPEC --revision 1 \
  --id cpu-metrics --source COMMIT --status unsatisfied \
  --evidence report:cpu-metrics-baseline --operation-id baseline-1
```

An explicit assessment is an Operator assertion. The automatic path writes its own receipt after integrated verification. The projection distinguishes missing evidence, stale evidence, and a current assessment. Reuse an obligation ID on a later spec revision with the same criterion and scope when the contract still applies. Evidence in this pilot is bound to the exact source commit.

## Enable the controller

Create `.servitor/actualization.json` in the project used to run Servitor:

```json
{"spec_id":"SPEC","target":"refs/heads/delivery","provider":"codex","parallel":2}
```

Use a configured provider that can return structured outcomes. The target must be an existing branch that is not checked out. This configuration authorizes the controller to deliver verified changes to that branch. The controller reads the current target commit and admitted obligations, and starts planning when outstanding gaps exist. `servitor step` can drive it one receipt at a time. `servitor run` drives the same loop continuously.

Use `servitor workflow instance list`, `servitor action list --instance ID`, `servitor telos graph`, and the obligation projection to inspect receipts. The canvas exposes planned Work, prerequisites, and the final target and commit. Unconfigured specs can still use the original **Implement this revision** fixture.

## Plan and integration contract

The Prioritizer returns a version 1 JSON object in its structured `plan` reference. Items name their obligations and real predecessors. A separate dispositions array accounts for gaps requiring no new item, including existing Work, an explicit blocker, or a justified no-change decision. Servitor validates the full dependency graph and planning snapshot before activating any planned item. Reconciliation uses stable IDs so a partial materialization can be replayed.

Independent items run in separate Work-scoped workspaces, bounded by the Project's configured parallelism and exclusive resource names. A dependent item starts from the retained combination of its actual predecessor receipts. An unsuccessful predecessor closes that route while unrelated Work can continue.

The final candidate is assembled from the integrated child receipts, separately tested and reviewed, then fast-forwarded through the existing Git publication gate. Conflicts, target movement, or failed verification leave the obligation available for inspection. Historical candidate and spec identities survive these failures. A planner decision or child completion cannot by itself mark an obligation satisfied.

The checked-in qualification uses real Git, controller, Workflow and Telos state with a deterministic provider fixture. A live self-hosting pilot additionally needs a real admitted improvement and an authorized integration target.
