# Telos interview web interface

Proposed first release. An operator can start an interview, answer questions, compare proposals, and approve a specific draft from a desktop or phone browser. The [interview CLI](telos-interview.md) owns the meaning of every operation.

## Running it

From a project checkout, run `servitor web [--port PORT]`. The command starts a foreground Node.js HTTP server bound to 127.0.0.1 and prints its URL once it is listening. Use 4317 by default and accept port 0 for an OS-assigned port. A bind error exits nonzero. Opening the URL or restarting the server has no workflow side effects.

Use Node's standard library and checked-in HTML, CSS and JavaScript. Cloning the repository and putting its bin directory on PATH is sufficient on a machine with the CLI prerequisites and Node installed. There is no npm install, build, CDN, or database setup for the web component. Only the web command requires Node. The server fixes its project working directory at startup and resolves the servitor executable and static assets relative to its installation.

The project controller runs independently with `servitor run`. The web server can inspect interviews and record decisions while the controller is stopped. Automatic stages continue when the controller runs. The UI describes an assessment as pending until it has evidence of progress.

## Operator experience

- **Home.** List interviews needing an answer or approval first, then ongoing and published interviews. Within each group, show most recently updated first. Each row has a title, state, and last activity. Provide a stable, bookmarkable URL per interview. Start with a brief and either a new title or an existing spec and its displayed revision.
- **Questions.** Display the interpreter’s Markdown questions together, with the brief and pinned spec available alongside them. One Markdown reply covers the round and can challenge a premise. On a narrow screen, keep the questions and reply in reading order and collapse the reference material.
- **Draft review.** Display the full proposed document and a line diff. For the first proposal against an existing spec, compare with the pinned base. For subsequent proposals, compare with the previous proposal by default and offer the base as an alternative. For the first proposal for a new spec, open the document directly. Identify both sides of each comparison. Distinguish additions and deletions using text markers as well as color. Offer request changes and approve for the displayed proposal.
- **Waiting and completion.** Keep the last substantive exchange visible during assessment or publication. Show any controller blocker verbatim as text. On publication, link to the exact published spec revision. Make the chronological transcript available throughout. Render Markdown safely, with raw HTML disabled. All decisions must work with a keyboard.

## HTTP and CLI contract

Use same-origin JSON requests under `/api`. IDs are opaque and URL-encoded as path segments. Each route invokes a fixed command using `spawn` with an argument array and the project cwd. Pass Markdown on stdin using the CLI’s file option with `-`. Return the CLI snapshot or receipt as JSON. Collect CLI list output into a JSON array, including an empty array when there are no rows.

| Method and path | Request | CLI operation |
| --- | --- | --- |
| GET /api/interviews | — | telos interview list |
| POST /api/interviews | id, brief, and either title or spec_id + expected_revision | telos interview start |
| GET /api/interviews/{id} | Optional history=1 | telos interview show, optionally --history |
| POST /api/interviews/{id}/answer | expected, operation_id, answer | telos interview answer |
| POST /api/interviews/{id}/request-changes | expected, operation_id, changes | telos interview request-changes |
| POST /api/interviews/{id}/approve | expected, operation_id, draft_revision | telos interview approve |
| GET /api/specs | — | telos spec list, projected to id, title and current_revision |
| GET /api/specs/{id}/revisions/{revision} | — | telos spec show --id ID --revision REV |

The browser generates an interview ID before submitting start. A retry sends the same ID and body. For decisions, it generates one operation ID per submission and freezes the whole payload, including the displayed sequence and draft digest. A successful write returns HTTP 200 and the original CLI receipt, including on replay. The browser then fetches the latest snapshot. Use the snapshot’s actions to render the available controls.

The browser keeps unsent text and any unacknowledged submission across reloads in the same tab, scoped to project, interview and visit. After an ambiguous network failure, retry the identical payload. A stale decision triggers a refresh and preserves the operator’s text for explicit reuse. Never apply old feedback to a new visit automatically. Approval always echoes the digest supplied with the draft the operator reviewed.

Poll visible interviews during assessing and publishing, with at most one snapshot request in flight per view. Refresh on navigation, focus, and after a write. Ignore late responses for a previous interview or an older sequence. Fetch history on demand for the transcript or comparison. A second tab’s decision becomes visible on refresh. The web server keeps no durable interview state.

## CLI additions and errors

Add project-scoped `telos interview list`, returning one summary per interview with id, title, state, sequence, and updated_at (latest transition time, or start time before the first transition). Read summaries in one query without loading draft bodies or invoking show per interview. Use project scope from the same mechanism as show. Expose a stable project identifier to the frontend for scoping saved browser input.

The CLI currently reports several failures as human-readable stderr. Give the web-facing commands machine-readable failure categories before making them an HTTP contract. Preserve human-readable diagnostics for terminal users. A stable error code maps to 400 for invalid input, 404 for an unknown interview or spec, 409 for conflicting replay, stale sequence, or draft mismatch, and 503 for temporarily busy storage. Unexpected execution failures return 500. Return a JSON error object with code and message. A controller blocker in a valid snapshot still returns 200.

## Serving boundary

This release serves one trusted operator through loopback or an SSH tunnel. The backend accepts only its configured local Host values and same-origin JSON writes. Serve a fixed set of assets, keep API responses uncached, and never take an executable, filesystem path, or project cwd from a request. Network-facing deployment and authentication are separate decisions.

## Acceptance

1. From a clean clone, start the UI without installing browser or server packages. Run the ordinary CLI on a machine without Node.
2. Use the browser to revise an existing spec. Answer a question, request a change, compare both drafts, approve, and open the exact published revision. The published Markdown equals the approved draft.
3. Drop the response after a decision commits. Reload and retry. The CLI returns the original receipt and history contains one transition.
4. Open the same draft in two tabs. Request changes in one, then try approving the old draft in the other. The stale approval fails and the newer proposal remains available.
5. Restart the web server mid-interview and stop the controller during assessment. The browser can recover the snapshot, shows the pending stage, and observes progress when the controller restarts.
6. Exercise a fresh project with no interviews, a new spec without a base, a controller blocker, and two projects served successively on the same origin. Saved input stays associated with the right project.
7. Complete the question and review flows on a narrow screen and using only the keyboard. Markdown containing raw HTML or scripts displays without executing it.
