# Telos interview CLI

Use `servitor telos interview` from the project directory. Each invocation reads its inputs, emits one JSON object on success, and exits. Markdown file options accept a path or `-` for stdin. Errors go to stderr with a nonzero exit status.

Start the project’s ordinary controller with `servitor run`. A controller serving another project workflow policy in the same project can also service interviews. Start and operator commands record decisions immediately. The controller handles assessment and publication asynchronously. An interface can disconnect and later read the current snapshot.

## Start and inspect

```sh
servitor telos interview start --id lending --title 'Library lending' --brief-file brief.md
servitor telos interview show --id lending
```

For an edit, replace `--title` with `--spec-id SPEC --expected REV`. This pins the original spec and its Markdown. Use `--provider NAME` to choose an installed interpreter provider. Ordinary interviews default to `codex`. An approval-driven interview uses the configured default provider or the planning provider when no default is set. Supplying an instance ID makes start replayable. Omitting it generates an ID. The start receipt describes the initial visit even on replay.

Servitor installs the applicable interview definition on first use and pins it to the interview. Ordinary CLI interviews use [revision 1](../workflows/telos-interview-v1.json). Approval-driven interviews use [revision 2](../workflows/telos-interview-v2.json). `show` returns the interview ID, definition revision, state, sequence, brief, title, optional base spec, and the operator actions available at that sequence. Use `--history` for the chronological transcript. Show is read-only and does not advance the interview.

| State | Snapshot and available actions |
| --- | --- |
| `assessing` | Servitor dispatches the interpreter with the initial brief, base spec and transcript. Use the [workflow Retry action](servitor.md#workflow-retry-and-recovery) to try a failed assessment again. The snapshot can also expose an `archive` action. |
| `awaiting_answer` | Display `questions` as Markdown. Submit one Markdown answer covering the round. |
| `awaiting_review` | Display `draft` and retain `draft_revision`. Request changes or approve that revision. |
| `publishing` | Servitor publishes the approved bytes. A reconciliation error appears in `blocker`. |
| `published` | `spec_ref` identifies the immutable Telos spec revision. |

## Archive a failed assessment

When the snapshot includes `archive` in its actions, pass the sequence from that snapshot. The failed action and interview history remain available for inspection. Archived interviews are hidden from the canvas.

```sh
servitor telos interview archive --id lending --expected "$sequence"
servitor telos interview show --id lending --history
```

## Submit an operator decision

The numbers in this example assume one question round followed by a proposal. Always send the sequence from the snapshot the operator saw.

```sh
servitor telos interview answer --id lending --expected 1 --operation-id reply-1 --answer-file answers.md
servitor telos interview request-changes --id lending --expected 3 --operation-id edit-1 --changes-file feedback.md
servitor telos interview approve --id lending --expected 5 --operation-id approve-1 --draft-revision "$draft_revision"
```

Generate one operation ID per decision and retain it across retries. A successful response is the Workflow transition receipt. The same operation and inputs replay after the interview has advanced. Conflicting reuse or a stale visit fails. An approval carries the digest shown in the snapshot. For approval-driven delivery, this digest covers the draft, its criteria, and the target branch. The interface should echo that value unchanged. After publication, inspect progress with `servitor telos delivery list`.

The interpreter can propose on the first assessment or ask further questions after any answer or change request. Waiting for the operator consumes no executor. Telos records the published revision and the publication operation in one transaction. If a spec advances independently, publication preserves that revision and reports the conflict. Start a new interview against the current revision to reconcile the competing changes.
