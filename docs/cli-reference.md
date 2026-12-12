# ServitorCLI command reference

For the usual two-terminal setup, start with the [project canvas and controller](../README.md#telos-project-canvas). This guide covers the commands behind project workflows and the independent scheduler.

- [Controller](#servitor) · [Workflow definitions](#workflow) · [Telos records](#telos) · [Work queue](#project-work-queue)
- [Direct scheduling](#use-from-any-project) · [Delegation](#delegation-and-reuse) · [Jobs](#jobs-and-continuations) · [Monitoring](#monitor-runs) · [Stopping a branch](#stopping-a-branch)
- [Provider failures](#provider-failures) · [Copilot permissions](#copilot-permissions) · [Session handles](#provider-session-handles)

## Servitor

`servitor step --policy PATH` takes one controller step.
`servitor run --policy PATH` keeps taking steps in the
foreground. The controller composes Workflow, the queue, Telos, and execution through
scheduled providers or local executables. See the [Servitor guide](servitor.md) for the policy,
executor protocol, inspection commands, and recovery behavior.
Use the [workflow Retry and recovery guide](servitor.md#workflow-retry-and-recovery) to retry a failed node or choose the project’s recovery provider.
See the [Telos interview CLI](telos-interview.md) for non-interactive specification interviews and the [actualization walkthrough](actualization.md) for obligation-driven delivery.

## Workflow

`servitor workflow` stores versioned state machines, instances, and
transition history in `workflow.sqlite3`. It shares Telos and the work
queue's project scope. Publish a definition from JSON and start an instance
on an exact revision. For example, from the ServitorCLI checkout:

```sh
servitor workflow definition publish --id delivery --expected 0 \
  --file docs/delivery-workflow.json
servitor workflow instance start --id delivery-42 --definition delivery --revision 1
servitor workflow transition list --id delivery-42
servitor workflow transition apply --id delivery-42 --expected 0 \
  --operation-id publish-spec --name publish_spec --ref "spec=$spec_ref"
```

The [delivery definition](delivery-workflow.json) includes a worker
failure branch, test and review loops, integration retries, and cancellation.
A definition names its initial state, states, terminal states, and allowed
transitions. Each transition can require named references. Callers decide
which transition to apply and what the referenced evidence establishes.
Publish a new revision to change the state machine for future instances.

Pass the sequence for the visit that produced a result. Each transition
advances the sequence, including self-loops. Replay with the same operation
ID and inputs to recover the original receipt. To pass review findings to
another executor, read the rejection transition's `refs.findings` and resolve
the pinned work reference through Telos.

Try the [workflow examples](workflow-examples/README.md) for a runnable review loop and a brief-to-release project.

### Recover queue submissions

Register a handoff for an active visit before submitting work. The response
contains a stable `submission_key` and the saved submission inputs.

```sh
servitor workflow handoff register --id delivery-42 --sequence "$sequence" \
  --name implement --ref "$work_ref" --provider worker-high
servitor queue submit --key "$submission_key" --ref "$work_ref" --provider worker-high
servitor workflow handoff attach --key "$submission_key" --queue-id "$queue_id"
```

Take `submission_key` from the handoff and `queue_id` from the queue receipt's
`id`. Match any registered tags and prerequisites when submitting. Queue keys
are optional and unique per project. Retrying with the same key and inputs
returns the same item, even after it has completed. Changed inputs conflict.

Use `workflow instance list --active` and `workflow handoff list --unlinked`
to find active instances and outstanding receipts. Use `queue first --key`
to look up a receipt, and `workflow handoff show --key` to check the visit
against the current sequence before starting queued work. Workflow and queue
commit independently, and callers handle stale items and work already in
progress. See `servitor workflow --help` for the full interface.

## Telos

`servitor telos` stores published specs, derived work, executions,
evidence, and acceptance decisions in `telos.sqlite3` alongside the queue and
run databases. It shares the work queue's project scope. The author supplies
Markdown files, and a single Markdown field per command can use `-` for stdin.

```sh
servitor telos spec publish --title 'Timer' --body-file spec.md
servitor telos work create --spec-id "$spec_id" --spec-revision 1 \
  --instructions-file task.md --criteria-file criteria.md
servitor queue submit --ref "$work_ref" --provider worker-high
servitor telos resolve --ref "$work_ref"
```

Take `spec_id` from the publication's `id` and `work_ref` from the work
revision's `ref`. The reference resolves to the same instructions, criteria,
and spec revision after later edits or supersession. Each command returns one
JSON object per record. See `servitor telos --help` for the
available reads and writes.

A dispatcher can record each attempt with `telos execution create --id
"$execution_id" --ref "$work_ref"`. Reuse the execution ID when replaying the
creation, and choose a fresh ID for a redispatch. Use `execution update` to
attach queue and run IDs and report observations. Fields can be filled in as
they become known. Existing observations and terminal status stay fixed.

Record artifacts with `telos evidence add` and cite their returned IDs with
`telos work accept`. Acceptance applies to the current work revision and
cites evidence from that revision. Passing `--expected` to a revision or
decision write ensures it applies to the revision the caller read.

A queue item that supplies an artifact for review completes when the artifact
is ready. Downstream work that needs acceptance can depend on a separate step
that completes after the decision. Execution records never hold a queue
claim. Queue and Telos writes commit independently, so callers can attach
known IDs after an interrupted handoff. Abandoned claims are recovered through
the queue's override, and a failed prerequisite leaves its dependents blocked
until the caller reissues them with replacement dependencies. Telos returns
exit status 75 on database contention after a bounded wait.

## Project work queue

Use `servitor queue` to coordinate work by opaque reference. Within a Git clone, the main checkout and its linked worktrees share one queue. Other clones have their own queues. Outside Git the current directory identifies the queue. Queue state is stored in `queue.sqlite3` alongside the runs database.

```sh
servitor queue submit --ref 'tasks/42' --provider worker-high --tag backend
servitor queue submit --ref 'reviews/42' --provider reviewer --after "$item_id"
servitor queue list --state pending
servitor queue first --ready --tag backend
servitor queue claim --provider worker-high --allow-tag backend
servitor queue complete --id "$item_id" --token "$token" --result 'commits/abc123'
```

Each operation prints one JSON object per returned item. Take `item_id` from the first submission’s `id` and `token` from the successful claim. Repeat `--after` for multiple prerequisites. Look up their results with `queue first --id "$prerequisite_id"`. Reusing a work reference creates another queue item.

List and first are read-only and use submission order. A claim takes the first matching pending item whose prerequisites have all completed. Providers are preferences and tags are arbitrary strings. The `worker-high` and `reviewer` names in these examples become executable provider aliases after the [example delivery team setup](example-team/README.md#provider-setup). Callers choose the filters. Repeated `--tag` requires every supplied tag on the item. Repeated `--allow-tag` requires every item tag to be in the supplied set. An empty match succeeds with empty stdout.

Release a claim with `queue release --id "$item_id" --token "$token"` to restore its original place in line. Use `queue fail --id "$item_id" --token "$token" --reason TEXT` for terminal failure. A failed prerequisite leaves its dependents blocked. Claims persist until explicitly resolved. For recovery, substitute `--override` for `--token "$token"` on release, complete or fail. This acts on the claim current at that instant and immediately invalidates its token.

## Use from any project

With the [`reviewer` provider](../README.md#add-a-project-provider) installed, run these commands in your project directory. The scheduler uses `at` independently of the project controller.

```sh
servitor schedule --provider reviewer --generation 1 --countdown 0 \
  --prompt "Summarize this directory"
servitor monitor --watch
```

The receipt includes a run ID and a command to follow that run. By default it starts in about a minute. Watch live to read successful provider output. The monitor retains run metadata after completion.

### Scheduling options

| Option | Effect |
| --- | --- |
| `--at "09:30 tomorrow"` | Choose a start time using Linux `at` syntax. The default is `"now + 1 minute"`. |
| `--generation 1` | Start at generation 1. Omit it on a root submission to enter the generation interactively. |
| `--countdown 0` | Run once without delegation. Use `2` for up to two generations of descendants. Omitting the root countdown allows unlimited depth. |
| `--role PATH` | Compose instructions in argument order. Roles alone can define the task. |
| `--file PATH` | Attach a text file. Repeat for more files. |
| `--name "Review migrations"` | Set a monitor label and start a new numbering sequence at `#1`. |

Servitor resolves role and file paths from the submitting directory and reads their contents **when the run starts**. A missing or unreadable file fails the turn before the job or provider starts.

### Delegation and reuse

An executor can schedule children with a new prompt or pass on its task with `--reuse`. For example, inside a run with delegation remaining:

```sh
servitor schedule --provider copilot --prompt "Review the changes"
servitor schedule --reuse --prompt "Check the rollback next"
```

Children inherit the next generation. A finite countdown decreases by one by default. An explicit child countdown must be nonnegative and strictly smaller than the parent's finite countdown. An unbounded parent can choose any nonnegative limit or leave its children unbounded. These rules also apply to `--reuse` and `--continue`. The limit controls depth, so siblings can still run independently.

With `--reuse`, the child inherits the provider, ordered roles, attached files, literal task input, and immutable job results. A new prompt follows the retained input and handoff. Each child gets a fresh footer.

- Use `--provider NAME` to switch adapters.
- Supply the complete replacement role list with repeated `--role` options. Replace attachments independently with repeated `--file` options. Omitted lists carry over unchanged.
- Legacy runs with snapshots or untyped references reject list replacement. Start a fresh task to use typed references.

### Run names

With `--role roles/common.md --role roles/reviewer.md`, the last role is primary and supplies the default label `reviewer #1`. The timeline preserves the supplied primary role path. Replacing roles starts a new naming sequence unless you specify a name.

An unnamed child or job continuation inherits its parent's label and increments the counter. Fallbacks keep the same counter. Siblings can share a label and number, so use the run ID to distinguish them.

## Jobs and continuations

A running executor can submit a command and choose which provider handles its result.

```sh
servitor job --resource build-test --command dotnet --arg build --arg -c --arg Release | servitor schedule --at "now + 5 minutes" --provider copilot --continue
```

The command runs in the submitting directory at the requested time. When it exits, the selected provider starts immediately, including on failure. Its prompt contains the caller’s original task and attached files, then the command, combined stdout and stderr, exit status, and a fresh ServitorCLI footer. Further jobs carry earlier results forward.

`servitor job` writes the command and its arguments as a NUL-delimited stream. `servitor schedule` queues them for later execution. Shell quoting preserves argument boundaries, including spaces and empty arguments. Each submission retains its own ordered input manifest (literal prompts, live file references and immutable execution evidence) so the caller can exit or schedule other jobs. Each continuation accepts one job. To review several checks together, run them in one script and submit that script as the job. A continuation counts as one child. A leaf cannot submit a job.

## Monitor runs

Run `servitor monitor` in the same Git worktree (or the same submission directory outside Git). It groups queued and running invocations and unresolved outcomes under their root. Completed intermediate generations stay collapsed. Siblings have separate run IDs. Children inherit the root's project even if they change directories.

- `servitor monitor --watch` refreshes every two seconds. From the main checkout it includes all registered worktrees of that repository. From a linked worktree it shows only chains rooted there. Add `--all` to include history.
- `servitor monitor --all` includes completed roots.
- `servitor monitor --run-id ID` shows an invocation's timeline, its parent and root, the last 8 KiB of available live output, and any recovery path. Full UUIDs resolve from any directory using the same runs database. In the main checkout, prefixes search all registered worktrees and must be unique. Combine with `--watch` to follow it.

New submissions write local metadata to `${XDG_STATE_HOME:-$HOME/.local/state}/servitor/runs.sqlite3`. The monitor reads it on demand. A missing runner or queued job is shown with an unknown outcome. Runs submitted before this feature have no record. SQLite retains metadata after completion. Successful provider output is only available live.

In an interactive `monitor --watch`, use Up/Down to select a run, Left/Right to collapse or expand its branch, and Enter to inspect its timeline and live output. Up/Down scroll the inspector. Escape returns to the selected run and `q` quits. The `job_exit` event records the command status separately from provider completion.

Jobs that write large logs to their own files can opt in to live display. The job receives `SERVITOR_JOB_LIVE_LOG`, a private registration path. Atomically publish two NUL-terminated fields there: the log's `stat -c '%d:%i'` identity and its absolute path. The monitor reads the final 8 KiB directly from that same regular file while the job runs. Invalid or unavailable registrations fall back to normal job output. This does not change the durable result or the continuation input; the runner removes the registration before starting the provider.

### Subscribe to an existing job

A successful `job | schedule --continue` submission prints a separate **Job ID** on stderr. The producer's run timeline also includes a `job_id` event. Share the full job UUID with any executor using the same account and state directory.

```sh
servitor schedule --after-job "$job_id" --provider codex \
  --prompt "Review the build result"
```

Use `--reuse --after-job "$job_id"` to carry the subscriber's own task forward. From an executor, each submission creates one child with the caller’s generation and countdown rules. For a root submission from an ordinary shell, pass `--generation 0` to skip the prompt. The scheduler records the dependency at creation. Its runner starts at `now` by default (or the requested `--at` time) and waits locally without invoking a provider or acquiring a build slot. Once the result exists it loads the current role and attachment files and starts the provider. Late subscribers read the same result immediately at runner startup. A nonzero command exit is delivered as evidence; stopping the producer before publication fails the waiting run. Stopping a subscriber follows its own run tree.

Job results, including combined output and exit status, are retained under the ServitorCLI state directory in `job-results/`. Each waiting runner checks once per second. Jobs submitted before this feature have no shareable ID.

## Provider failures

Every adapter supports `SERVITOR_<NAME>_FALLBACK`. Uppercase the adapter name and replace each hyphen with two underscores (`my-agent` becomes `MY__AGENT`). For example, `export SERVITOR_CODEX_FALLBACK=copilot` sends failed Codex turns to Copilot. Set `SERVITOR_COPILOT_FALLBACK=codex` for the reverse direction.

Adapters can signal temporary failure with exit status `75`. For other ordinary failures the runner also recognizes common network diagnostics on the final output line, including connection resets, connection timeouts, temporary DNS failures, and interrupted streams. It retries the same provider after 5 seconds and then 10 seconds. Other failures go directly to fallback or recovery. Each retry receives previous failure output and a reminder to check existing work before repeating actions. Retries and fallback in the same scheduled turn use the same materialized file contents; subsequent turns reload the files.

The fallback gets the same retry allowance and runs in the same generation with the task, attachments, prior job results, failed provider’s combined output, and exit status. The job itself runs only once. The previous provider may already have changed files or queued children.

If no fallback is configured or the fallback also fails, the runner prints a recovery file path and exits with the last provider’s status. Files are stored under `${XDG_STATE_HOME:-$HOME/.local/state}/servitor/failures/` and include the full handoff prompt. Successful runs print the provider’s combined output on completion.

## Bundled examples

The repository includes [Codex](../providers/codex) and [GitHub Copilot](../providers/copilot) adapters you can use directly or study when writing your own. See [Copilot permissions and SDK setup](#copilot-permissions) for the Copilot example. The following Codex examples illustrate how several provider names can select different settings for the same tool.

| Provider | Model | Reasoning effort |
| --- | --- | --- |
| `codex` | Native default | Native default |
| `codex-astra-high` | `gpt-6.2-astra` | high |
| `codex-sol-medium` | `gpt-6.2-sol` | medium |
| `codex-sol-low` | `gpt-6.2-sol` | low |

Select an adapter with `--provider`, for example `--provider codex-sol-medium`. The adapters above inherit the native Codex sandbox and approval configuration. All GPT-6.2 adapters require Codex CLI 0.166.0 or later and access to the selected model.

## Copilot permissions

Install the pinned Copilot SDK into the ServitorCLI checkout once to use the bundled adapter for workflow stages with a result contract.

```sh
npm ci --prefix "$HOME/ServitorCLI/lib/copilot-sdk"
```

The SDK uses your installed, authenticated Copilot CLI. The SDK requires Node 20.19+ on Node 20, or Node 22.12+. To choose the model and reasoning for a contracted Copilot run, export `COPILOT_MODEL` and `SERVITOR_COPILOT_REASONING_EFFORT` before scheduling. Plain-text runs and `schedule --result-json` without a contract use the CLI directly.

Scheduled Copilot sessions run unattended. To approve all tools for jobs submitted from your current shell, export the setting before you schedule them:

```sh
export COPILOT_ALLOW_ALL=1
servitor schedule --provider copilot --prompt "Review the changes" --generation 1 --countdown 0
```

For a single job, prefix the `servitor schedule` command with `COPILOT_ALLOW_ALL=1`. The queued job inherits the setting, and descendants can inherit it too. The value `1` auto-approves tools. The literal value `true` also trusts the working directory and loads its configured extensions and hooks.

To grant Copilot access to an additional directory, set
`SERVITOR_COPILOT_ADD_DIR` to its absolute path before scheduling.
The adapter passes it as `--add-dir` to the CLI or as an additional session directory to the SDK. The setting is inherited by descendants.

For narrower permissions, open Copilot interactively in the target project and choose **don't ask again in this repo** when approving a tool. Copilot saves location-specific approvals in `~/.copilot/permissions-config.json` by default. To allow a command for one Copilot invocation, use `--allow-tool` with its shell command pattern.

[Copilot CLI permission guide](https://docs.github.com/en/copilot/how-tos/copilot-cli/use-copilot-cli/allowing-tools) · [CLI environment variables](https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-command-reference)

## Stopping a branch

Use `servitor drain` to pause a project controller, reconcile its in-flight results, and stop it. [Controller drain guide](servitor.md#drain-and-stop-the-controller)

Run `servitor stop --run-id ID` with the ID from the receipt or a unique prefix from the monitor. Use the root ID for the entire chain. The command records the stop in SQLite before cleaning up. Future submissions and queued starts in that branch are refused, including retries and fallback. Finished work and files are retained.

On Linux, stop uses Perl and pidfds to terminate a recorded runner and its attached process tree. Independently detached processes and remote work may need separate cleanup. The monitor shows `stopping` while cleanup is pending. If submission is still in progress, its queue receipt triggers cleanup when it arrives. If the submitter has exited, stop checks the queue for the run ID. It removes recorded runner temporary files after process cleanup succeeds. If cleanup is interrupted or fails, repeat `stop` with the same ID. A queue entry whose ownership cannot be verified is fenced from starting work. The stop fence also applies to previously queued scripts that use this checkout's recorder.


## Shared build/test resource queue

Builds and tests can be submitted as jobs with an explicit resource class:

```sh
servitor job --resource build-test --command make --arg test |
  servitor schedule --provider codex-sol-medium --continue
```

`build-test` is a single shared slot per operating system user. It is coordinated by an OS file lock under `${XDG_STATE_HOME:-$HOME/.local/state}/servitor/resources/`, outside the repository, so all projects and Git worktrees run by that user share the same slot. A job waits for the slot, runs while holding it, then releases it before its continuation provider starts. Queue wait and command execution time are reported separately in the job result. Process exit or termination releases the lock automatically.

Use this class for builds and test suites that should run one at a time. Ordinary jobs without a resource class remain parallel. The current lock serializes access without guaranteeing strict FIFO ordering.

## Scheduled dispatch receipts

For machine-driven dispatch, `schedule --launch-key UUID --json --result-json`
returns a JSON receipt containing `run_id`. Replaying an identical keyed request
recovers its run. A conflicting request fails. An ambiguous `at` submission
can be replayed because scheduler entry is fenced by run ID. `run show RUN_ID`
reports state and the structured result together with its producing provider
attempt. Structured adapters write `{"outcome":"ok","refs":{}}` to
`SERVITOR_RESULT_FILE` or emit the object on stdout. The Codex
adapter captures its final message. `--guard PATH` optionally runs an executable
with the run ID immediately before each provider attempt.

## Provider session handles

`schedule` prints the ServitorCLI run ID when the run is queued. A scheduled Codex
adapter uses `codex exec --json` and records the `thread_id` as soon as Codex
emits `thread.started`. The handle is available while the provider runs and
remains in the run history afterward.

```sh
servitor run sessions "$run_id"
servitor monitor "$run_id"
```

The first command takes the full ServitorCLI run ID and emits one JSON object per
provider attempt in launch order. Each attempt has its own ID, timestamps,
exit status, and a nullable `session_handle`. Retries and fallbacks keep
their own records. A run created before attempt tracking can return no rows.
The monitor shows recorded session handles in the run timeline.

To continue a previous attempt, supply the whole task context for the next turn.

```sh
servitor schedule --resume-attempt "$attempt_id" --generation 2 \
  --prompt "Apply the review findings" --file pinned-task.md --file findings.md
```

The scheduler defaults to the previous provider. Use `--provider NAME` to
choose another. The provider receives the same rendered input it would get
for a fresh run. The source attempt must have exited. The new run records
`source_attempt_id` and each invocation reports `session_mode` through
`run sessions`.

A provider can use `SERVITOR_RESUME_PROVIDER` and
`SERVITOR_RESUME_HANDLE` to decide whether it can reuse the
session. The bundled Codex adapter resumes a handle from the same provider
and uses the continuation's checkout. Text-only and other providers can
start fresh. The Codex adapter starts fresh if Codex confirms the saved
session is missing before a turn starts. Other resume failures leave an
inspectable failed run for the caller to handle.
