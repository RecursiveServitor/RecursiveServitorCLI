# ServitorCLI

ServitorCLI coordinates AI coding agents on Linux. Start with a brief on a web canvas, settle open questions, and approve a specification. A delivery workflow can then assign independent tasks to agents in parallel and verify their combined changes before updating a local Git branch.

**What did we agree to, what changed, and how do we know it works?** Each work item links to the exact specification revision it implements. Follow those links on the canvas to inspect the original decision, the work an agent performed, and the evidence behind acceptance.

[Get started](#setup) · [Operate a project](#operating-a-project) · [Configure providers](#providers) · [Browse the guides](#guides-and-reference)

## How Servitor works

Run two processes in the same project directory.

- **`servitor web`** opens a local canvas where you submit briefs, review proposals, follow dependencies, and answer questions.
- **`servitor run`** runs the controller. It advances workflows, dispatches work through your project's providers, and records the results. You can close the browser while it works.

The two processes share project state. If the controller is stopped, you can still inspect the graph and record decisions. Automatic stages continue when the controller runs again.

## Setup

- **CLI** — Install Git, Perl with its standard modules, and `sqlite3`.
- **Scheduled execution** — Install `at` and start the `atd` service.
- **Providers** — Add the executables you want Servitor to run to your project’s `.servitor/providers/` directory. Each filename becomes a provider name. See [Add a project provider](#add-a-project-provider).
- **Web canvas** — Install Node.js 22 or later. The browser assets ship with the checkout.

```sh
git clone https://github.com/RecursiveServitor/ServitorCLI.git "$HOME/ServitorCLI"
export PATH="$HOME/ServitorCLI/bin:$PATH"
servitor --help
```

Add the `export` line to your shell configuration to keep it across sessions. Update with `git -C "$HOME/ServitorCLI" pull --ff-only`.

## Telos project canvas

For a first interview, use an empty directory outside any Git checkout. Inside a checkout, Servitor uses the Git project and its configuration.

The bundled **Interview** workflow uses the provider name `codex` by default. In the demo directory, you can supply your own [structured provider](#executable-interface) under that name, [select a workflow with a different provider](docs/servitor.md#project-workflow-entry-points-and-publication-subscriptions), or use the bundled example with an authenticated Codex CLI on `PATH`.

**Terminal 1** — Start the canvas and open the printed loopback URL.

```sh
mkdir -p "$HOME/servitor-demo"
cd "$HOME/servitor-demo"
servitor web
```

**Terminal 2** — Start the controller in the same directory. It runs automatic workflow stages in the foreground. You can still inspect the canvas and record decisions while the controller is stopped.

```sh
export PATH="$HOME/ServitorCLI/bin:$PATH"
cd "$HOME/servitor-demo"
servitor run
```

The default **Interview** workflow helps you turn a brief into a specification. Try this in the composer and click **Send**.

> Add a CSV export that respects the active report filters.

1. Answer any questions on the canvas. For example, should the export include just the current page or every matching row?
2. Check the proposal for a testable answer. If the report has 125 matches across five pages, how many data rows should the CSV contain? Request changes if the proposal leaves that open.
3. Approve the proposal. The controller publishes the specification. Use **Show history** to revisit the brief and interview, or drag the spec onto the composer to start a revision.

Prefer a terminal? The [interview CLI](docs/telos-interview.md) lets you submit a brief, inspect questions, and approve a specific draft from a script.

### From specification to code

The empty-directory demo ends at a published spec. For automated delivery, start in a Git checkout and follow the [delivery walkthrough](docs/actualization.md) **before approving a proposal**.

- Pick an existing local branch that Servitor may advance. The default is `delivery`. Leave it unchecked out in all worktrees.
- Select the delivery workflow in `.servitor/workflows.json` and start `servitor run` so the controller registers the subscription before publication.
- Check the acceptance criteria and target branch in the proposal. For eligible revisions, the workflow runs independent work in parallel and verifies the combined changes before advancing the branch.

Inspect the result on the published spec or run `servitor telos delivery list` to see the verified commit or a blocker.

## Operating a project

On the canvas, select a node to inspect its prerequisites, dependents, and execution history. Open **Activity** in the **Canvas** menu to find decisions marked **Waiting for you**. Attach one to the composer to answer it in context.

If a node fails, inspect its output and use **Retry** to continue that work. If the outcome is uncertain, the node shows **Investigating**. Follow the [recovery guide](docs/servitor.md#workflow-retry-and-recovery) for that case.

Run these commands from the project directory.

| Command | When to use it |
| --- | --- |
| `servitor status` | Check controller state. |
| `servitor project subscriptions` | Inspect which workflows respond to project events. |
| `servitor monitor --watch` | Follow scheduled runs and inspect live output. |
| `servitor pause` | Hold new launches and publication while existing work continues. |
| `servitor drain` | Wait for work already dispatched by the controller, reconcile results, and stop the controller. |
| `servitor resume` | Lift the pause. After a drain, also restart `servitor run`. |

To shut down cleanly, run `servitor drain` in the project directory. The pause survives shutdown. Run `servitor resume` before restarting `servitor run`. Stop the web server separately with Ctrl+C.

## Providers

A provider is an executable. You choose what runs for each task or workflow stage. A shell script can launch an agent CLI, call a remote API, run a local model, or perform a deterministic check without a model. Servitor uses the same interface for all of them.

### Add a project provider

From the Git checkout root (or the project directory outside Git), install your executable under the name you want to use in Servitor. For example, if your adapter is in `./my-agent`:

```sh
install -Dm755 ./my-agent .servitor/providers/reviewer
```

Select it with `--provider reviewer` or set a workflow stage's `provider` to `reviewer`. Use lowercase ASCII letters or digits, optionally separated by single hyphens or underscores. Project providers take precedence over bundled providers of the same name.

Servitor discovers providers before each submission and lists them in delegation instructions. For managed workspaces, the controller selects the provider from the project's configuration and runs it in the task workspace.

### Executable interface

- **Input** — Read the assembled prompt from standard input. The program must be able to run unattended.
- **Completion** — Exit with zero on success. A nonzero exit can trigger a [configured fallback](docs/cli-reference.md#provider-failures).
- **Structured results** — For workflow stages such as interviews, read the allowed outcomes and required references from the file named by `SERVITOR_RESULT_CONTRACT`. Write the matching JSON object to `SERVITOR_RESULT_FILE` or emit it on standard output. See the [executor contract](docs/servitor.md#policy-and-executor-contract) and [result format](docs/cli-reference.md#scheduled-dispatch-receipts).

Fallback, resume, and reassignment use the same provider names. If a resume resolves to a different executable path, Servitor starts a fresh provider session with the supplied context.

### Bundled examples

See the [example adapters](providers/) for Codex and GitHub Copilot. The [provider examples](docs/cli-reference.md#bundled-examples) show how to expose several model and reasoning settings under different names.

### Copilot permissions

The bundled Copilot adapter uses a pinned SDK for structured workflow stages. See [SDK installation and unattended permissions](docs/cli-reference.md#copilot-permissions).

### Scheduled dispatch receipts

The scheduler returns a run ID when it queues a task. Use `servitor run show RUN_ID` to inspect its state and structured result. See the [receipt and result format](docs/cli-reference.md#scheduled-dispatch-receipts).

## Guides and reference

| Goal | Guide |
| --- | --- |
| Review or revise a specification | [Canvas](docs/telos-interview-web.md) · [Interview CLI](docs/telos-interview.md) |
| Deliver verified changes to a branch | [Delivery walkthrough](docs/actualization.md) · [Example team](docs/example-team/README.md) |
| Configure what happens after approval | [Workflow entry points and subscriptions](docs/servitor.md#project-workflow-entry-points-and-publication-subscriptions) |
| Inspect or automate project operations | [Controller guide](docs/servitor.md) · [CLI reference](docs/cli-reference.md) |

### Direct scheduling and recursive delegation

You can also run `servitor schedule` independently of the canvas and controller. Use it for a standalone task or let an executor delegate to children. Independently scheduled jobs continue through a controller drain. See [scheduling and delegation](docs/cli-reference.md#use-from-any-project), [job continuations](docs/cli-reference.md#jobs-and-continuations), and [stopping a run tree](docs/cli-reference.md#stopping-a-branch).

## License

GNU Affero General Public License, version 3 or later (AGPL-3.0-or-later). See [LICENSE](LICENSE).
