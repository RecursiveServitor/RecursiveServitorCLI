# Agent ergonomics

ServitorCLI should let an agent dispatch work, lose its local context, and recover the same job, outcome, and reason for waiting from durable records. Keep the existing Unix commands and the distinctions between Work, workflow visits, queue claims, jobs, runs, and provider attempts. Compose their records for inspection where an agent currently has to join them by hand. [Ownership contract](../ownership.md)

The observations below were checked against `c5558ee`. The three P1 findings were reproduced on Forge with disposable state, a mock scheduler, and a mock provider where needed. The proposed commands and behavior describe future work.

## P1 · Complete submission receipts

A keyed `schedule --json --continue` submission returns `run_id` on stdout. It prints `Job ID: …` on stderr only on the first successful submission. Repeating the same key recovers the run ID but gives a restarted caller no job ID to pass to `--after-job`. [Scheduler](../../schedule)

Persist the complete submission receipt before handing off to the scheduler. Include `job_id` when a command was submitted. Return the same receipt on successful replay and support read-only lookup by launch key. Keep the existing JSON `run_id` field and human-readable diagnostics. A conflicting request with the same key should return a machine-readable conflict. A scheduler response lost after acceptance must preserve both identities and fence duplicate command entry.

**Acceptance.** Drop the first response after submission commits. Start a fresh caller, replay the identical request, and look it up by key. Both paths recover the original run ID and job ID. A subscriber attaches using the recovered job ID. Record one command execution. Repeat with a conflicting body and verify that it cannot change the original receipt.

## P1 · Inspect command results and continuation runs

A command in the reproduction exited `7` and its mock continuation succeeded. `run show` reported `finished` and supplied no command exit status. The command result was retained as text under the job ID. An agent needs to distinguish command execution, provider execution, and the outcome that Workflow applies. [Run inspection](../../run) · [Job result capture](../../schedule)

Expose the job's state, exact command exit status, and a durable evidence reference through the CLI. Keep the provider attempt and its result independently readable. Provide a project- and parent-filtered run listing so the caller can find outstanding work without a locally saved run ID. Describe an unresolved command result as pending or unavailable, according to the stored state. Agents should be able to query it on resume or arrange a continuation.

**Acceptance.** Recover the result of a command that exits `7` after its provider finishes successfully. Also exercise a successful command followed by a failed provider, an output-less command, and a run awaiting a command result. Verify that each phase can be inspected on its own and that run discovery respects project scope.

## P1 · Replay queue settlement

After a successful `queue complete`, repeating the write with the original claim token fails with `No matching current claim`. The current row can help reconstruct what happened, but the caller has to perform another read and interpret the outcome. [Queue settlement](../../queue) · [Workflow operation receipts](../../workflow)

Give `complete`, `fail`, and `release` an operation ID and a durable receipt. Apply the settlement and write the receipt in the same transaction. An identical replay returns that receipt. Conflicting reuse and a stale claim should produce distinct results. Replaying a prior release after the item is claimed again should return the old receipt without touching the newer claim.

**Acceptance.** Lose the response after each of the three settlement operations. Recover the original receipt from a new caller, try replaying a changed payload, and verify that an old token or replay cannot settle a new claim.

## P2 · Resource-managed commands from workflow executors

`job` serializes a command for `schedule --continue`. Controller-launched scheduled executors have a zero countdown, which makes the continuation route unavailable to them. There is no equivalent path through these commands for a workflow executor to run a command under the existing `build-test` resource limit and receive a receipt without launching a provider. [Job interface](../../job) · [Controller dispatch](../../servitor)

Give authorized workflow executors a command-only submission path that uses the shared resource runner and returns durable evidence. Bind it to the current Work, visit, and workspace when applicable. Retain the controller's existing authority over delegation, and ensure cancellation and workspace cleanup account for active commands.

**Acceptance.** From a zero-countdown workflow executor, submit a test command under `build-test` while another task holds the slot. The command waits for the slot, runs once, and records the result against the right visit without invoking a continuation provider. Exercise cancellation and confirm that a workspace in use remains available until the command settles.

## P2 · Explain blocked work

A queued dependent can report `ready: false` and prerequisite IDs. To find the reason it is waiting, an agent has to look up those entries and may also need the workflow, action, and run records. [Queue reads](../../queue) · [Controller inspection](../../servitor)

Provide a read-only trace from a Work ref or workflow instance. Include the pinned revision, active visit, current action or run, unmet prerequisites with their states, and evidence references. Use the existing records as the source for each fact. Make it clear when progress requires operator action, an outstanding dependency, or a retryable preparation fix.

**Acceptance.** Query a blocked dependent, an interview awaiting an answer, and a workflow visit with a preparation blocker. Each result names the reason, the relevant record, and any recorded action available to resolve it.

## P2 · Predictable machine invocation

With closed stdin, root `schedule --json` stops at the `Generation:` prompt unless the caller supplies a generation. `run show --help` exits `255`, as does an unknown run. An empty queue lookup instead returns success with empty stdout. [Scheduler argument handling](../../schedule) · [Run argument handling](../../run) · [Queue output](../../queue)

Give machine mode explicit noninteractive defaults. Make help succeed at each supported command level, provide stable error codes for invalid input, missing records, conflicts, and busy storage, and document the empty-result contract. Preserve established JSON-lines output and keep human diagnostics off machine stdout.

**Acceptance.** Invoke the machine-oriented commands with stdin closed. Exercise help, successful empty queries, malformed input, missing records, stale state, and busy storage. Verify that a caller can classify each case without parsing a prompt or an English diagnostic.

## Implementation order

1. Ship complete submission receipts and separate command outcomes together. The first end-to-end milestone is recovering the same job ID and exact command exit code after the caller loses its response.
2. Add replayable queue settlement. Reuse the operation-receipt pattern already used for workflow transitions.
3. Build the read-only trace and the command-only resource path on those receipts. Fold explicit machine-mode and help behavior into the CLI changes, preserving existing consumers.
