# Actualization

Configure a Git project once to plan and deliver changes from approved Telos proposals.

## Approval-driven delivery

Select the bundled delivery workflow in `.servitor/workflows.json`.

```json
{
  "version": 1,
  "workflows": {"delivery": "builtin:telos-delivery"}
}
```

The [bundled artifact](../workflows/telos-delivery.json) subscribes to `telos.spec.published` for revisions with approved criteria and a delivery admission. It uses the local `delivery` branch by default. Choose an existing local branch that Servitor may advance and leave it unchecked out while the controller runs. To change the branch, providers, or Work concurrency limit, copy the artifact into the project and point the selection at the copy. The subscription preparation declares the target and concurrency, and the parent and child stage policies select their own providers. Start the controller to activate the subscription before publishing revisions you want delivered.

Existing approval-driven configurations in `.servitor/actualization.json` still work. Servitor translates their branch, providers, and parallelism into the same bundled subscription. For example, an existing checkout can continue to use:

```json
{"mode":"approved-specs","target":"refs/heads/delivery","provider":"codex","parallel":2}
```

Start `servitor run` in the project checkout. Open the canvas with `servitor web`, submit a brief, and answer any clarifying questions. The proposal shows the spec, the criteria Servitor will verify, and the delivery branch. Approve the proposal to queue delivery. Servitor creates the Work, runs independent items concurrently, and advances the branch after combined verification. Revised proposals carry their own approved criteria. Keep the existing approval-driven interview entry point when you want that proposal and approval experience.

Use `servitor telos delivery list` or the published spec on the canvas to inspect delivery status, the resulting commit, or a blocker. A completed delivery retains its evidence at the commit it verified.

## Provider overrides in existing configuration

Use the `providers` object to select a different adapter for each stage. The names resolve through [the project's provider directory](../README.md#providers).

```json
{
  "mode": "approved-specs",
  "target": "refs/heads/delivery",
  "providers": {
    "planning": "prioritizer",
    "implementation": "implementer",
    "testing": "validator",
    "review": "reviewer"
  },
  "parallel": 2
}
```

Set `provider` to supply a default for any omitted stage. A configuration with only `provider` uses that adapter throughout. Supply all four stage names when you omit the default. Testing and review each use their configured adapter for individual Work and for the combined candidate that gates delivery. For an approval-driven interview, Servitor uses the default provider when given and the planning provider otherwise. An explicit `telos interview start --provider NAME` overrides that choice for the interview.

Servitor records the stage providers when it starts a batch and carries them into its Work workflows and planning retries. For a selected artifact, provider edits apply to later subscriptions. A running batch keeps its pinned policies. Projects using `.servitor/actualization.json` retain the existing rule that changing a provider revokes authorization for the running batch.

## Single-spec delivery

The following walkthrough covers the existing `spec_id` configuration. In this mode, define the criteria for each spec revision explicitly.

Use a [configured provider](../README.md#providers) that supports structured results. This walkthrough creates a disposable repository and uses the bundled `codex` provider. For an existing project, run from the checkout that will host the controller, use its published spec ID and revision, and choose a delivery branch you authorize Servitor to advance.

```sh
cd "$(mktemp -d)"
git init -q
git config user.name 'Servitor example'
git config user.email 'servitor-example@example.test'
printf '#!/bin/sh\necho hello\n' > greet
chmod +x greet
git add greet
git commit -qm 'Add greeting command'
git branch delivery
```

The delivery branch must already exist and stay unchecked out in every worktree during publication. In the following output, check that no worktree has `branch refs/heads/delivery`. Verify that the controller account can create Git commits and that Git supports the merge command used to combine sibling candidates.

```sh
target=refs/heads/delivery
source=$(git rev-parse --verify "$target^{commit}")
git worktree list --porcelain
git var GIT_AUTHOR_IDENT
git var GIT_COMMITTER_IDENT
git merge-tree --write-tree "$source" "$source"
```

Publish the example spec. If you published a spec through the canvas, take the ID and revision from its publication and start with the obligation definition.

```sh
publication=$(printf '%s\n' 'When run with --help, greet prints Usage: greet. With no arguments it prints hello.' |
  servitor telos spec publish --title 'Greeting command help' --body-file -)
spec_id=$(printf '%s\n' "$publication" | perl -MJSON::PP -0777 -ne 'print decode_json($_)->{id}')
revision=1
```

Define the criterion for this revision. The example's baseline script prints `hello` unconditionally, so record that source as unsatisfied. In a real project, use evidence from the configured branch tip. A missing assessment is also a gap and can prompt a verification item.

```sh
servitor telos obligation define --spec-id "$spec_id" --revision "$revision" \
  --id greet-help --scope greet --criterion 'greet --help prints Usage: greet.'
git show "$source:greet"
servitor telos obligation assess --spec-id "$spec_id" --revision "$revision" \
  --id greet-help --source "$source" --status unsatisfied \
  --evidence "git:$source:greet" --operation-id "greet-help-baseline-$source"
servitor telos obligation list --spec-id "$spec_id" --revision "$revision" --source "$source"
```

Once the initial obligations and evidence are recorded, create `.servitor/actualization.json` at the root of the controller's Git checkout. This configuration authorizes the controller to advance the delivery branch. It applies to this spec ID across revisions. Use the same checkout when running the canvas and controller so both read that configuration.

```sh
mkdir -p .servitor
(
  set -C
  cat > .servitor/actualization.json <<CONFIG
{"spec_id":"$spec_id","target":"$target","provider":"codex","parallel":2}
CONFIG
)
planning=$(servitor step)
printf '%s\n' "$planning"
instance=$(printf '%s\n' "$planning" | perl -MJSON::PP -0777 -ne 'print decode_json($_)->{instance}')
```

The first step in this fresh project reports `planning_requested` and an instance ID. Run `servitor run` in a second terminal in the same checkout and use the original shell for inspection. You can also drive the loop one receipt at a time with repeated `servitor step`. The canvas shows the planned Work, prerequisites, and the final target and commit. Specs outside this configuration can use the canvas's **Implement this revision** action to start a single-Work delivery. See the [canvas guide](telos-interview-web.md#implement-a-published-spec).

## Inspect delivery and accept Work

Use the planning instance ID from the receipt, Workflow list, or canvas. The history includes the integrated commit after a successful delivery. Re-resolve the delivery tip before inspecting obligations because `list` defaults to the current checkout's `HEAD`.

```sh
servitor workflow instance list
servitor workflow transition history --id "$instance"
servitor action list --instance "$instance"
servitor telos graph
source=$(git rev-parse --verify "$target^{commit}")
servitor telos obligation list --spec-id "$spec_id" --revision "$revision" --source "$source"
servitor telos work list --spec-id "$spec_id" --spec-revision "$revision" --state open
```

The parent reaches `done` after integrating the verified candidate. A subsequent reconciliation records satisfaction for the implemented obligations at that exact delivery commit. Each Work item has its own acceptance decision and can still be open. Inspect its evidence before accepting the current Work revision. Set `work_id` and `work_revision` from the Work record, choose `evidence_id` from that revision's evidence, and write the acceptance rationale to `rationale.md`.

```sh
servitor telos evidence list --work-id "$work_id"
servitor telos work accept --id "$work_id" --expected "$work_revision" \
  --evidence "$evidence_id" --rationale-file rationale.md
servitor workspace list
```

The controller removes eligible task workspaces after Work is accepted or superseded. The workspace list shows any cleanup blocker. See [task workspace cleanup](servitor.md#candidate-submission) for retention and recovery behavior.

## Publish and admit the next revision

Publish the next revision through the canvas or the CLI. This example carries the original criterion forward and adds a new one.

```sh
printf '%s\n' 'When run with --help, greet prints Usage: greet. With no arguments it prints hello. The repository README documents both forms.' |
  servitor telos spec publish --id "$spec_id" --expected "$revision" --body-file -
revision=2
servitor telos obligation define --spec-id "$spec_id" --revision "$revision" \
  --id greet-help --scope greet --criterion 'greet --help prints Usage: greet.'
servitor telos obligation define --spec-id "$spec_id" --revision "$revision" \
  --id greet-docs --scope README.md --criterion 'The README documents greet and greet --help.'
source=$(git rev-parse --verify "$target^{commit}")
servitor telos obligation list --spec-id "$spec_id" --revision "$revision" --source "$source"
```

Run `define` for every applicable criterion on the new revision, even when reusing an existing obligation ID. A new revision with zero definitions contributes zero gaps to planning. An earlier assessment applies when the obligation ID, criterion, scope, and source commit all match. The projection reports `stale_evidence` when earlier evidence exists but no longer applies, and `missing_evidence` when there is no assessment history for that obligation. If all definitions and initial evidence must be part of the same planning snapshot, stop the controller before publishing and restart it after recording them.

## Diagnose idle or blocked work

`servitor run` reconciles eligible Workflow visits and unfinished actions from durable state. An open Telos Work record needs a workflow or dispatcher to execute it. A stopped controller can leave decisions waiting for reconciliation. Check the same project checkout in each command.

| What you see | What to inspect or do |
| --- | --- |
| `step` reports `idle` | Read the latest published revision, list its obligations at the current delivery tip, and list Workflow instances. An empty projection means there are no definitions for that revision. If every obligation is satisfied, there is nothing to plan. A terminal attempt can also leave the controller idle. |
| `step` reports `waiting` | Read any blocker in the receipt. Run `servitor status` for pause state and outstanding actions, and `servitor action list --instance "$instance"` for visit-specific actions. Use `servitor resume` if the controller is paused and you intend to resume launches and publication. |
| An action is `preparation_blocked` | Use `servitor action show ACTION_ID` to read the blocker. Correct its cause and let the controller retry that visit. For a failed run or unclear outcome, follow [Retry and recovery](#retry-and-recovery). |
| The parent is terminal, such as `blocked`, `rejected`, `observed`, or `cancelled` | Read its transition history and actions for the reason or plan dispositions. The same spec revision, delivery ref, delivery commit and gap snapshot reuse the recorded request identity. Restarting the controller or changing only provider or parallelism leaves that identity intact. A new applicable assessment, a new admitted revision, or a moved target can produce a new request if gaps remain. |

## Retry and recovery

Open the failed workflow node and select **Retry**. This applies to planning, implementation, testing, review, and other workflow stages. A retry of a known failure keeps the same node, pinned inputs, and role instructions. Leave the controller running to pick up the queued attempt.

When Servitor cannot establish what an attempt accomplished, the node shows **Investigating**. The recovery executor checks the available evidence. Any question for the operator appears on the same node and can be answered through the composer. If the investigation stops with an unresolved outcome, **Retry** starts another investigation. Choose the recovery provider with `recovery.provider` in `.servitor/workflows.json`. The default is `codex`. [Workflow retry and recovery](servitor.md#workflow-retry-and-recovery)

From the CLI, read the node’s retry descriptor with `servitor telos graph` and use its action ID, visit, and attempt ID.

```sh
servitor workflow retry --id "$action" --expected "$visit" \
  --attempt "$attempt" --operation-id "$operation_id"
```

Generate a UUID for `operation_id` when you request a retry. If the acknowledgement is lost, resend the same inputs and operation ID to recover the receipt. For an invalid structured result, `servitor run show RUN_ID` identifies the saved diagnostics, including the rejected result.

For an older batch that cancelled dependents after an executor error, use **Retry** on the failed Work workflow node. Servitor checks that the original spec revision, delivery base, and workspace checkpoint still apply. It reopens the existing batch and restores only the dependent visits cancelled because of that failure. The original cancellations and failure remain in history. A single-spec project can use its current provider configuration for the resumed work.

### Retry a failed planning attempt

An older delivery record may show **Retry planning** after a terminal planning failure or a rejected plan before Work was created. That path creates a replacement workflow and keeps the original in history. Its CLI equivalent is `servitor actualization retry --instance INSTANCE_ID`. The replacement requires an unchanged target tip and gap evidence, current authorization, and a free delivery lane.

## Planner and integration contract

The planning provider acts as Prioritizer and returns outcome `ok` with `refs.plan` containing a JSON-encoded string. The following `plan.json` example accounts for four gaps.

```json
{
  "version": 1,
  "items": [
    {
      "id": "help",
      "mode": "implement",
      "instructions": "Add greet --help.",
      "criteria": "greet --help prints Usage: greet.",
      "priority": 2,
      "obligations": ["greet-help"],
      "requires": [],
      "resources": []
    },
    {
      "id": "docs",
      "mode": "implement",
      "instructions": "Document both invocation forms.",
      "criteria": "README shows both forms.",
      "priority": 1,
      "obligations": ["greet-docs"],
      "requires": [],
      "resources": []
    },
    {
      "id": "check",
      "mode": "verify",
      "instructions": "Check both CLI invocation forms together.",
      "criteria": "The documented examples match greet output.",
      "priority": 1,
      "obligations": ["greet-examples"],
      "requires": ["help","docs"],
      "resources": []
    }
  ],
  "dispositions": [
    {
      "obligation": "greet-locales",
      "kind": "blocked",
      "reason": "Supported locales need an operator decision."
    }
  ]
}
```

Encode it in the scheduler’s [structured result format](../README.md#scheduled-dispatch-receipts). The bundled Codex adapter translates its own structured reply into this format.

```sh
perl -MJSON::PP -0777 -ne 'print encode_json({outcome => "ok", refs => {plan => $_}}), "\n"' plan.json
```

The plan has version `1`, up to 32 items, and a disposition for each gap the items leave uncovered. Item IDs must be unique. Each item lists its obligations, actual predecessors, and any exclusive resource names. Higher integer priorities start first among eligible items. A `verify` item checks its prepared source without an implementation visit. Dispositions are `covered`, `blocked`, or `no_change`, each with a reason. A `covered` disposition also needs a `work` reference to existing open Work for the same spec revision that is eligible for reuse. Dispositions preserve the planning decision. Satisfaction is recorded after integrated verification of the obligations addressed by plan items.

Servitor validates the plan against the current spec, source and gap evidence before starting Work. Reconciliation uses stable IDs so a partial materialization can be replayed. The configured `parallel` limit defaults to 2 and accepts values from 1 through 99. It bounds active Work slices, including their testing and review, while resource names reserve exclusive use across active slices. A dependent item starts from the retained combination of its predecessors' integrated commits. When a prerequisite fails, its dependents show **Blocked by** the prerequisite and remain eligible to run after it integrates. Work with satisfied prerequisites can continue. Explicitly cancelling a prerequisite cancels work that requires it.

The final candidate is assembled from integrated child receipts, tested and reviewed in separate visits, and fast-forwarded through the Git publication gate. Conflicts, target movement, or failed verification preserve the candidate history and the obligation for inspection. The [actualization fixture](../tests/actualization.t) exercises real Git, controller, Workflow, and Telos state with a deterministic provider. A live self-hosting pilot needs an admitted improvement and an authorized integration target.
