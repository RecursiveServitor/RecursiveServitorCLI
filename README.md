# ServitorCLI

ServitorCLI coordinates AI coding agents on Linux. Start with a brief, refine it into a specification, and follow the work through implementation and verification. The `servitor` command and a local web canvas share the same project history.

Suppose you ask for a CSV export that respects the filters on a report. Does that mean the current page or every matching row? A **Telos interview** gives you a chance to settle that question before implementation. Each work item points to the exact specification revision it was given, so you can later check which behavior the agent was asked to deliver and inspect the evidence for it.

## Setup

- **CLI** — Install Git, Perl with its standard modules, and `sqlite3`.
- **Scheduled execution** — Install `at` and start the `atd` service.
- **Agents** — Ordinary interviews default to Codex. Put the Codex CLI on your `PATH` and configure it for unattended use. For GitHub Copilot, see [Copilot permissions and SDK setup](#copilot-permissions).
- **Web canvas** — Install Node.js 22 or later. The browser assets ship with the checkout.

```sh
git clone https://github.com/RecursiveServitor/ServitorCLI.git "$HOME/ServitorCLI"
export PATH="$HOME/ServitorCLI/bin:$PATH"
servitor --help
```

Add the `export` line to your shell configuration to keep it across sessions. Update with `git -C "$HOME/ServitorCLI" pull --ff-only`.

## Telos project canvas

For a first interview, use an empty directory outside any Git checkout. Inside a checkout, Servitor uses the Git project and its configuration.

**Terminal 1** — Start the canvas and open the printed loopback URL.

```sh
mkdir -p "$HOME/servitor-demo"
cd "$HOME/servitor-demo"
servitor web
```

**Terminal 2** — Start the controller in the same directory. It runs automatic workflow stages in the foreground. You can still inspect the canvas and record decisions while the controller is stopped.

```sh
cd "$HOME/servitor-demo"
servitor run
```

1. In the canvas, choose the interview workflow beside **Send** and submit a brief such as “Add a CSV export that respects the active report filters.”
2. Answer any clarifying questions. Review the proposal and request changes if the behavior is ambiguous.
3. Approve the proposal to publish a specification. To revise it later, drag the spec onto the composer. **Show history** brings back the original brief and interview.

**To deliver code**, use a Git checkout and [configure the delivery workflow](docs/actualization.md) before publishing. The bundled workflow subscribes to eligible spec publications, runs independent work in parallel, and advances a local branch after combined verification. By default, it targets the local `delivery` branch. Create that branch first and leave it unchecked out in all worktrees.

## Operating a project

Run these commands from the project directory.

| Command | When to use it |
| --- | --- |
| `servitor status` | Check controller state. |
| `servitor project subscriptions` | Inspect which workflows respond to project events. |
| `servitor monitor --watch` | Follow scheduled runs and inspect live output. |
| `servitor pause` | Hold new launches and publication while existing work continues. |
| `servitor drain` | Wait for work already dispatched by the controller, reconcile results, and stop the controller. |
| `servitor resume` | Lift the pause. After a drain, also restart `servitor run`. |

A drain leaves the project paused. Independently scheduled jobs have their own lifecycle. See [Stopping a branch](#stopping-a-branch) to stop a scheduled run and its descendants.

## Guides and reference

- **Specify a change** with the [canvas](docs/telos-interview-web.md) or the [non-interactive interview CLI](docs/telos-interview.md).
- **Run a single task** with [direct scheduling](#use-from-any-project), then [monitor the run](#monitor-runs) or [continue after a job](#jobs-and-continuations).
- **Configure a team** with [provider adapters](#providers) and the [multi-role delivery example](docs/example-team/README.md).
- **Build a workflow** using [Telos records](#telos), the [project work queue](#project-work-queue), [workflow definitions](#workflow), and the [controller](#servitor).
- **Investigate a failure** with the [retry and recovery guide](docs/servitor.md#workflow-retry-and-recovery).

## Providers

A provider is an executable adapter. Put project adapters in `.servitor/providers/` at the Git checkout root or, for a plain directory, in the directory where you run Servitor. A project adapter takes precedence over a bundled adapter with the same name. The scheduler sends the assembled prompt on standard input and uses the adapter’s exit status to decide whether to invoke a fallback.

The bundled Codex adapters provide distinct execution strategies:

| Provider | Model | Reasoning effort |
| --- | --- | --- |
| `codex` | Native default | Native default |
| `codex-astra-high` | `gpt-6.2-astra` | high |
| `codex-sol-medium` | `gpt-6.2-sol` | medium |
| `codex-sol-low` | `gpt-6.2-sol` | low |

Select an adapter with `--provider`, for example `--provider codex-sol-medium`. The adapters above inherit the native Codex sandbox and approval configuration. All GPT-6.2 adapters require Codex CLI 0.166.0 or later and access to the selected model.

Use lowercase ASCII letters or digits in provider names, optionally separated by single hyphens or underscores. For example, save this as `.servitor/providers/reviewer` and mark it executable with `chmod +x .servitor/providers/reviewer`.

```sh
#!/bin/sh
exec "$SERVITOR_BUILTIN_PROVIDERS/codex-sol-medium" "$@"
```

Select it with `servitor schedule --provider reviewer` or name it in a workflow's provider field. Servitor discovers providers before each submission and lists them in delegation instructions. Fallback, resume, and reassignment use the same names. If a resume resolves to a different adapter path, it starts a fresh provider session with the supplied context. When the controller dispatches into a managed workspace, the adapter comes from the controller's project configuration and runs in the task workspace.

## Use from any project

```sh
servitor schedule --provider codex --prompt "Summarize this directory" --generation 1 --countdown 0
```

Use `--role roles/common.md --role roles/reviewer.md` to compose instruction files in the supplied order. The last role is the primary role and determines the default monitor name (`reviewer #1`). Role files can supply the entire task. Add `--prompt` when you have specific instructions. An explicit `--name` overrides the display name. The timeline in `monitor --run-id ID` records the primary role path as supplied, including on continuations that inherit the input. `schedule --reuse` carries the entire role list and advances the naming sequence. To switch roles while retaining task context, pass the complete replacement list, for example `schedule --reuse --role roles/common.md --role roles/other.md`. This starts a new naming sequence unless an explicit name is supplied.

Add `--name "Review migrations"` to label an invocation in the monitor. An explicit name starts at `#1`. An unnamed child or job continuation inherits its parent’s name and advances the counter by one. Siblings can share a label and counter and have distinct run IDs. Setting `--name` again starts a fresh sequence. A fallback keeps the same name and counter. Recursion generation and countdown are independent of naming. Each successful submission prints `servitor monitor` with its full run ID alongside the `at` receipt.

This queues a single generation-1 leaf. Set the countdown to 2 to allow two generations of descendants. Omit the countdown for unlimited depth. Omit the starting generation to enter it interactively. Replace `codex` with the name of the provider you want to run. Repeat `--file PATH` to include more text files. `--role` and `--file` retain absolute paths resolved from the submitting directory; their current contents are read at execution time. A missing or unreadable file fails the turn before any job or provider runs.

Inside an executor, `servitor schedule --reuse` inherits the provider, role list, ordinary file list, literal task input and immutable job results. Override the provider with `--provider`, replace the entire role list by supplying one or more `--role` arguments, or replace the entire ordinary file list by supplying one or more `--file` arguments in order. Omitting `--file` preserves the previous list, independently of the role list. Omitting `--role` preserves every inherited role, even when ordinary files are replaced. Append an instruction with `servitor schedule --reuse --prompt "Check the rollback next"`. New references follow the retained input and handoff. Legacy queued runs retain their original snapshots or untyped references; role/file replacement is rejected for those runs because the old role cannot reliably be distinguished from ordinary files. Start a fresh task to adopt replacement semantics. The child gets a fresh footer and follows the usual generation, countdown, and naming rules.

Set the start time for an individual submission with `--at`. It accepts a quoted Linux `at` expression such as `"now + 5 minutes"` or `"09:30 tomorrow"`. The default is `"now + 1 minute"`.

Each executor can schedule multiple children with `servitor schedule --provider copilot --prompt "Review the changes"`. Children inherit the next generation. By default a child of an unbounded parent is unbounded, and a child of a finite parent has its countdown reduced by one. Use `--countdown N` to explicitly bound a child: any nonnegative integer for an unbounded parent, or a nonnegative integer strictly less than a finite parent's countdown. This also applies to `--reuse` and `--continue`. A finite parent cannot create an unbounded child. At zero the executor runs as a leaf and cannot schedule any children. Countdown limits depth, not the number of siblings.

## Jobs and continuations

A running executor can submit a command and choose which provider handles its result.

```sh
servitor job --resource build-test --command dotnet --arg build --arg -c --arg Release | servitor schedule --at "now + 5 minutes" --provider copilot --continue
```

The command runs in the submitting directory at the requested time. When it exits, the selected provider starts immediately, including on failure. Its prompt contains the caller’s original task and attached files, then the command, combined stdout and stderr, exit status, and a fresh ServitorCLI footer. Further jobs carry earlier results forward.

`servitor job` writes the command and its arguments as a NUL-delimited stream. `servitor schedule` queues them for later execution. Shell quoting preserves argument boundaries, including spaces and empty arguments. Each submission retains its own ordered input manifest (literal prompts, live file references and immutable execution evidence) so the caller can exit or schedule other jobs. Each continuation accepts one job. To review several checks together, run them in one script and submit that script as the job. A continuation counts as one child. A leaf cannot submit a job.

## Monitor runs

In an interactive `monitor --watch`, use Up/Down to select a run, Left/Right to collapse or expand its branch, and Enter to inspect its timeline and live output. Up/Down scroll the inspector. Escape returns to the selected run and `q` quits. The `job_exit` event records the command status separately from provider completion.

Jobs that write large logs to their own files can opt in to live display. The job receives `SERVITOR_JOB_LIVE_LOG`, a private registration path. Atomically publish two NUL-terminated fields there: the log's `stat -c '%d:%i'` identity and its absolute path. The monitor reads the final 8 KiB directly from that same regular file while the job runs. Invalid or unavailable registrations fall back to normal job output. This does not change the durable result or the continuation input; the runner removes the registration before starting the provider.

Run `servitor monitor` in the same Git worktree (or the same submission directory outside Git). It groups queued and running invocations and unresolved outcomes under their root. Completed intermediate generations stay collapsed. Siblings have separate run IDs. Children inherit the root's project even if they change directories.

- `servitor monitor --watch` refreshes every two seconds. From the main checkout it includes all registered worktrees of that repository. From a linked worktree it shows only chains rooted there. Add `--all` to include history.
- `servitor monitor --all` includes completed roots.
- `servitor monitor --run-id ID` shows an invocation's timeline, its parent and root, the last 8 KiB of available live output, and any recovery path. Full UUIDs resolve from any directory using the same runs database. In the main checkout, prefixes search all registered worktrees and must be unique. Combine with `--watch` to follow it.

New submissions write local metadata to `${XDG_STATE_HOME:-$HOME/.local/state}/servitor/runs.sqlite3`. The monitor reads it on demand. A missing runner or queued job is shown with an unknown outcome. Runs submitted before this feature have no record. SQLite retains metadata after completion. Successful provider output is only available live.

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

## Copilot permissions

Install the pinned Copilot SDK into the ServitorCLI checkout once to use the bundled adapter for workflow stages with a result contract.

```sh
npm ci --prefix lib/copilot-sdk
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

Use `servitor drain` to pause a project controller, reconcile its in-flight results, and stop it. [Controller drain guide](docs/servitor.md#drain-and-stop-the-controller)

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

List and first are read-only and use submission order. A claim takes the first matching pending item whose prerequisites have all completed. Providers are preferences and tags are arbitrary strings. The `worker-high` and `reviewer` names in these examples become executable provider aliases after the [example delivery team setup](docs/example-team/README.md#provider-setup). Callers choose the filters. Repeated `--tag` requires every supplied tag on the item. Repeated `--allow-tag` requires every item tag to be in the supplied set. An empty match succeeds with empty stdout.

Release a claim with `queue release --id "$item_id" --token "$token"` to restore its original place in line. Use `queue fail --id "$item_id" --token "$token" --reason TEXT` for terminal failure. A failed prerequisite leaves its dependents blocked. Claims persist until explicitly resolved. For recovery, substitute `--override` for `--token "$token"` on release, complete or fail. This acts on the claim current at that instant and immediately invalidates its token.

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

The [delivery definition](docs/delivery-workflow.json) includes a worker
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

Try the [workflow examples](docs/workflow-examples/README.md) for a runnable review loop and a brief-to-release project.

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

## Servitor

`servitor step --policy PATH` takes one controller step.
`servitor run --policy PATH` keeps taking steps in the
foreground. The controller composes Workflow, the queue, Telos, and execution through
scheduled providers or local executables. See the [Servitor guide](docs/servitor.md) for the policy,
executor protocol, inspection commands, and recovery behavior.
Use the [workflow Retry and recovery guide](docs/servitor.md#workflow-retry-and-recovery) to retry a failed node or choose the project’s recovery provider.
See the [Telos interview CLI](docs/telos-interview.md) for non-interactive specification interviews and the [actualization walkthrough](docs/actualization.md) for obligation-driven delivery.

### Scheduled dispatch receipts

For machine-driven dispatch, `schedule --launch-key UUID --json --result-json`
returns a JSON receipt containing `run_id`. Replaying an identical keyed request
recovers its run. A conflicting request fails. An ambiguous `at` submission
can be replayed because scheduler entry is fenced by run ID. `run show RUN_ID`
reports state and the structured result together with its producing provider
attempt. Structured adapters write `{"outcome":"ok","refs":{}}` to
`SERVITOR_RESULT_FILE` or emit the object on stdout. The Codex
adapter captures its final message. `--guard PATH` optionally runs an executable
with the run ID immediately before each provider attempt.

### Provider session handles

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

## License

GNU Affero General Public License, version 3 or later (AGPL-3.0-or-later). See [LICENSE](LICENSE).
