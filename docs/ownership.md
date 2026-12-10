# Servitor domain contract

The operator or delegated project policy supplies authority. Components record different facts about the same project.

| Subject | Decision or event | Authority | Durable record |
| --- | --- | --- | --- |
| Specification | Admit a revision | Operator or delegated specification publisher | Telos spec ID and revision |
| Work | Set the instructions and criteria | Delegated planner | Telos Work revision pinned to a spec revision |
| Visit | Apply a named edge | Caller authorized by project policy | Workflow instance, sequence and operation receipt |
| Dispatch | Claim or settle a queue entry | Claim holder or explicit override | Queue entry, token and settlement |
| Execution | Invoke a provider | Scheduler under project policy | Run, attempt and actual provider |
| Candidate | Approve or request changes | Reviewer selected by policy | Controller decision, subject revision, evidence and transition |
| Obligation | Assess satisfaction for a source commit | Operator or authorized actualization policy | Telos assessment with obligation fingerprint, commit and evidence reference |
| Work | Accept the Work revision | Operator or delegated acceptance policy | Telos acceptance with rationale and evidence IDs |
| External target | Apply an effect | Effect adapter under pinned project policy | Recorded intent, operation ID and destination receipt |

A session can resume an attempt's context. A workspace belongs to the task. Its immutable submitted candidate can outlive both. A controller action reconciles one workflow visit and may span several operational states. Queue tokens are claims; their lifetime extends to settlement, release or override.

Tidepost reached its terminal visit when the local delivery branch contained the approved revision. Work was still open and the project had no publication receipt. Night Relay added a publication visit and its project controller explicitly accepted Work with the test, review and release evidence. Each fact can therefore be reconstructed independently. These histories predate controller decision bindings and retain their original provenance.

See the [runtime contracts](servitor.md), [Unix actualization walkthrough](unix-actualization.md), and [architecture plan](plans/servitor-architecture.md).
