# Workflow examples

## 1. Try a review loop from the shell

The [review definition](review.json) has three states. A worker submits a draft, a reviewer can request changes, and approval ends the instance. Run this from an RSCLI checkout with `recursive-servitor` on your PATH. The subshell uses a temporary state directory so you can repeat the example.

```sh
(
  set -eu
  export XDG_STATE_HOME="$(mktemp -d)"
  trap 'rm -rf -- "$XDG_STATE_HOME"' EXIT
  wf() { recursive-servitor workflow "$@"; }

  wf definition publish --id draft-review --expected 0 --file docs/workflow-examples/review.json
  wf instance start --id example --definition draft-review --revision 1
  wf transition apply --id example --expected 0 --operation-id submit-1 --name submit --ref draft=v1
  wf transition apply --id example --expected 1 --operation-id review-1 --name request_changes --ref 'findings=Explain how to restart.'
  wf transition apply --id example --expected 2 --operation-id submit-2 --name submit --ref draft=v2
  wf transition apply --id example --expected 3 --operation-id review-2 --name approve --ref verdict=accepted
  wf instance show --id example
  wf transition history --id example
)
```

The final state is `done` at sequence 4. History preserves both drafts and the findings that prompted the revision. The references here are literal strings. A project can use a commit ID, artifact path, or Telos work reference when a later executor needs to retrieve the underlying material.

## 2. Deliver a game from a brief with Servitor

Night Relay started with one input, `brief=BRIEF.md`. The operator supplied the workflow, policy and stage instructions. Executors chose the game mechanics, wrote the spec and tests, and derived a Telos task. The project extended the [delivery definition](../delivery-workflow.json) with a `releasing` state between integration and `done`.

| Visit | Executor or operation | What advances the workflow |
| --- | --- | --- |
| Specification | Scheduled provider | Publishes the spec in Telos and returns its ID. |
| Writing tests | Scheduled provider | Commits an acceptance suite and returns its commit as `suite`. |
| Defining work | Scheduled provider | Creates a Telos task and returns its revision-qualified `work` reference and the pinned suite. |
| Implementing | Scheduled provider in the task workspace | Signals `ready`. Servitor checkpoints the workspace and supplies `candidate`. |
| Testing | Project test script | Runs the pinned suite against an archive of the candidate. A failure returns the report to implementation. |
| Reviewing | Separate scheduled executor | Plays the candidate in a browser. Approval carries a verdict. A change request carries findings back to implementation. |
| Integrating | Servitor Git publication | Fast-forwards the delivery branch to the tested and approved revision. |
| Releasing | Project release script | Pushes the approved revision and tag and returns the release URL. |

For example, the review stage in the project policy maps the executor's two possible outcomes to named workflow transitions:

```json
{
  "provider": "codex-sol-medium-forge",
  "outcomes": {"approved": "approve", "changes": "request_changes"}
}
```

An executor returning `changes` supplies `refs.candidate` and `refs.findings`, as required by the `request_changes` transition. Servitor passes those findings and the pinned task to the next implementation visit.

The first release took one candidate through all 11 acceptance tests and independent offline browser review. The project controller then recorded Telos acceptance with the test, review and release evidence, and Servitor removed the task workspace. That run took the approval branch. The shell example above exercises the change-request branch.

The following files are pinned to the release in the private Night Relay repository:

- [Workflow definition](https://github.com/RecursiveServitor/NightRelay/blob/v0.1.0/.recursive-servitor/delivery.json) and [executor policy](https://github.com/RecursiveServitor/NightRelay/blob/v0.1.0/.recursive-servitor/policy.json)
- [Brief](https://github.com/RecursiveServitor/NightRelay/blob/v0.1.0/BRIEF.md) and [stage instructions](https://github.com/RecursiveServitor/NightRelay/blob/v0.1.0/AGENTS.md)
- [Test adapter](https://github.com/RecursiveServitor/NightRelay/blob/v0.1.0/.recursive-servitor/test), [release adapter](https://github.com/RecursiveServitor/NightRelay/blob/v0.1.0/.recursive-servitor/release) and [controller entry point](https://github.com/RecursiveServitor/NightRelay/blob/v0.1.0/.recursive-servitor/operate)

When adapting this workflow, choose provider executables available on your host and supply your project's test command, publication branch and release destination. The [Servitor guide](../servitor.md) documents the executor request, result format and task workspace contract.
