# Servitor architecture validation

Runtime commit `68cffde` passed 433 tests across 29 test files. The [ownership contract](../ownership.md) uses Tidepost and Night Relay to distinguish finishing a workflow, accepting Work and publishing a revision. The [controller reference](../servitor.md) describes the decision, effect and child records.

## Fresh project

[Glasshouse Ledger v0.1.0](https://github.com/RecursiveServitor/GlasshouseLedger/releases/tag/v0.1.0) is an offline greenhouse management game. The release link requires access to the private repository. The planner chose one Work item so that weather, player choices, persistence and the final ledger could be tested together across a complete season. The project took 18 minutes 4 seconds from workflow creation to publication. It had one implementation attempt, two independent review sessions and zero rework cycles. The executor sessions ran sequentially.

| Stage | Executor time | Input tokens | Cached subset | Output tokens |
| --- | ---: | ---: | ---: | ---: |
| Plan | 153 s | 334,988 | 301,696 | 6,565 |
| Implement | 648 s | 2,410,930 | 2,359,552 | 28,605 |
| Task review | 136 s | 924,502 | 885,888 | 5,028 |
| Release review | 116 s | 491,532 | 458,112 | 4,594 |

Figures are the final cumulative usage of four distinct Codex sessions. Billed currency cost was unavailable.

### Trace the release

The publication receipt on parent `campaign-1` identifies operation `777e67e7-dced-405e-a2f8-dbd97d62b0b6` and revision `36e6f1889b3a2f0f08e4508162cefb7dca9799bd`. Parent release review `6fc8c1be-428b-4d11-8728-cc92f12d9857` approved that revision. Join `assemble-1` received it from child `task-e9ed9734-c187-4cb0-8bc1-6710b8c355fb`. The candidate integrated unchanged. Telos accepted Work `e9ed9734-c187-4cb0-8bc1-6710b8c355fb` revision 1 against spec `3eaa383b-6495-42d8-ae3a-3578924a4591` revision 1 with evidence `35f5866e-55ab-471a-9821-4d6fe0650c2d`. The task review records its provider, attempt and pinned policy. The project driver omitted the optional authority on the separate Telos acceptance record.

Both reviewers reported 12 passing game checks. Release review also played directly from disk in offline Chromium, used keyboard and touch at 360 CSS pixels, transferred an in-progress season to a fresh session, reached two different endings, and retained JSON export after a simulated storage failure.

### Recovery and project ownership

The project used Workflow child start, list and join in place of its own child creation, status projection and join bookkeeping. Its driver retained decomposition, dependency interpretation, acceptance criteria, merge strategy and selection of the release target. We deliberately restarted that driver during implementation. It recovered the existing child, invoked implementation once, joined the approved revision once and removed the task workspace. Before publication we also backfilled the digest of the project's unchanged release adapter after fixing runtime digest pinning. This was an operator intervention on the experimental configuration.

### Cases covered by fixtures

- [Admission](../../tests/admission.t) exercises sibling candidates, clean and conflicting integration, changed spec and evidence for a replaced candidate.
- [Effect recovery](../../tests/effect-recovery.t) and [GitHub release](../../tests/github-release.t) exercise interrupted publication, partial success, conflicting destinations and outcomes requiring operator resolution.
- [Workflow composition](../../tests/workflow.t) exercises repeat child requests, duplicate delivery, exact join membership, superseded visits, independent work and stale external input.

The live project demonstrates composition and restart with a single task. Sibling integration and conflict recovery have deterministic coverage. Live parallel decomposition remains an open empirical question.
