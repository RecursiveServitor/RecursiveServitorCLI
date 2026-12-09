# Architecture review of RSCLI as Servitor

9 December 2026. Design review of RSCLI at `5642537`, informed by the Forge workflow histories for Tidepost, Night Relay and Harbor of Ash. Recommendations below are proposals. The interview interface and deployment topology are outside the review.

## What has been demonstrated

| Project | Evidence | Limit of the result |
| --- | --- | --- |
| Tidepost | A reviewer returned a playable candidate because its map and controls could not be used together on a small phone. The revised candidate passed review and integrated. | Workflow reached its terminal state with Telos work still open. The project had defined integration as its endpoint. |
| Night Relay | Scheduled executors derived the spec, suite and task from the brief. The same candidate passed 11 tests, offline browser review, integration and release. A project script recorded acceptance from the evidence and drove workspace cleanup. | Its work-definition instructions prescribed one task. |
| Harbor of Ash | The planner could choose the breakdown. It chose one task because forecasts, dispatch, shelter demand and save/restore shared campaign state. Review caught a real cancellation defect. Rework, integration, whole-game review and publication completed. | A project dispatcher implemented dependency expansion and joining. The actual plan never exercised sibling integration. The planner's rationale is inspectable. Optimality is unmeasured. |

Treat RSCLI as a working implementation of the Servitor runtime. The .NET design repository supplies the vocabulary and the intended authority boundaries. The Linux implementation supplies evidence about which abstractions survive contact with real work. A language migration or common service host would settle very little of what follows.

## One product, several independently meaningful facts

Operator intent becomes a versioned specification. Work identifies an obligation relative to it. Activities produce candidates, observations and judgments. Authorized decisions say what those results establish. This interpretation of the original Servitor framing fits both autonomous delivery and an interview that suspends for the operator.

| Question | Authority for the answer |
| --- | --- |
| What outcome and constraints apply? | An admitted Telos spec revision, with the operator or delegated source of the decision. |
| What change or investigation is owed? | A Work identity with pinned instructions and criteria. Telos already records this well. |
| What procedure applies and where are we? | A versioned workflow definition and instance history. Each entry into a state is a distinct visit. |
| What should happen for this visit? | Project policy binds the visit to an executor, an operation, or an external decision. The controller records and reconciles the action. |
| Who currently holds the dispatch? What actually ran? | Queue claim, scheduler run and provider attempt answer three different questions. |
| What did the work produce? | A candidate or artifact revision. An observation names its subject and the conditions under which it was made. |
| Has someone accepted it? Has it shipped? | A scoped acceptance decision and a publication receipt respectively. Either may matter independently. |

Tidepost gives a concrete test for this vocabulary. “Integrated”, “accepted” and “released” had three different truth values or records. A single status called “complete” would discard information the operator needed. Keep the independent records. Give each project an explicit definition of what its terminal outcome promises.

## The principal architectural gap is composition

The three games exercised the same runtime differently. Tidepost handed control back after integration. Night Relay's wrapper selected evidence for acceptance and waited for cleanup. Harbor's dispatcher read a plan, checked dependencies, started child instances, integrated approved candidates, joined the results, and arranged release review. Those scripts made the experiments possible. They also show exactly where a project author currently becomes a runtime author.

The exact acceptance policy, merge strategy and release destination belong to the project. Recovering a child launch, identifying which children belong to a particular parent visit, and recording which results satisfied a join have the same meaning for a game, a research project and an interview. My first candidate for extraction is **a durable parent-visit to child-instance relationship**, including the identity of the requested operation and the terminal result the parent is waiting for. A repeated request after interruption should recover the same child. External operator input is another legitimate reason to suspend a visit. Waiting should occupy zero executor sessions.

Keep three distinct relationships visible. A plan says one Work item requires an outcome from another. A workflow describes how one process can advance. Queue prerequisites constrain the dispatch of particular queue entries. For example, “the campaign can be playtested after save/restore is integrated” must remain true even if its implementation run fails and the queue entry is replaced. Project-level dependencies need a durable reference to the required result. A queue ID alone has the wrong lifetime. Harbor's “all prerequisites integrated” is one valid project policy. Other plans may depend on a published contract, dataset or operator decision.

I would keep plan authoring project-specific for now. Extract the parent/child contract first, exercise it with naturally occurring work, then decide which further orchestration semantics repeat. A general graph language would commit the system to decisions the experiments have barely touched.

## Evidence has a subject, and composition can change it

Today a transition can require a named reference. Servitor can build visit context by overlaying references from earlier transitions in sequence. That is convenient for carrying findings into rework. It also permits a new candidate and an old report to coexist in the same context. Workflow validates the presence of the names. The built-in Git publication path separately checks candidate identity and test/review history, including recognizable delivery-stage names. That special handling protects the example and reveals a missing reusable boundary.

Consider candidates A and B derived from the same base. Each passes its own review. A integrates first. B then merges cleanly to produce C. The merge establishes compatibility at the Git level. B's test receipt continues to describe B. The system needs an explicit basis for admitting C, such as a combined test, a compatibility check for the properties claimed, or project policy that accepts the residual risk. The same question arises when the spec changes under a running task. A historical result stays valid about its original inputs. Applying it to the new revision is a separate judgment.

Start small. At a consequential transition, record the **subject revision, applicable work/spec revision, evidence reference and deciding authority or policy**. A publication receipt also needs the actual target and resulting revision. Keep free-form findings and judgments in Markdown. Keep identities and relationships queryable. Freeze or resolve evidence to durable content when it underwrites a decision. A local path works as a locator while the host and file survive. It is a weak archival identity.

This would let two projects apply different release policies to the same evidence without teaching the controller that every project has stages named `testing` and `reviewing`. Datum can later evaluate how predictive those checks were. Telos can record which obligations an authorized decision considered satisfied. A reviewer’s recommendation, its evidence, and the authority to accept it remain individually inspectable.

## Control, effects and failure

Preserve the two state machines. Workflow states express business progress. The controller's action states express operational progress through dispatch, launch, result capture and application. A provider crash while delivering a verdict and a reviewer intentionally requesting changes demand different responses. Explicit states, stable operation IDs, expected sequences, reservations and execution receipts already give RSCLI a sound basis for this distinction.

The limit is the external effect. A process can publish a release and die before recording success. A stable local action ID helps only if the destination can recognize the operation or the controller can inspect its result. For each consequential effect, define what makes replay safe, how to recognize prior success, and when the result is genuinely unknown. Git compare-and-swap is a good implementation for branch movement. An operator decision can resolve an uncertain effect. A blanket exactly-once promise would hide the hard case.

Also make **authority** a property distinct from method. A role file supplies context. A queue claim controls who may settle that entry. A project policy chooses an adapter. A Forge executor may possess the operating-system credentials to update main regardless of what its role says. The game runs demonstrated cooperation with the procedure. They provide no evidence that the procedure enforces its own boundaries. For a trusted single-host prototype, documenting this distinction is adequate. Before sharing credentials across trust boundaries, make the authority to apply canonical effects explicit and enforce it at the effect boundary.

## The functional-executor idea already pays rent

The workspace provider gives successive executors a materialized directory for one task, turns dirty contents into a durable checkpoint, and pins a submitted candidate independently of later edits. This is a practical implementation of an important part of the immutable-world design. A reviewer can inspect the precise submission even after work resumes. Preserve this abstraction and let Git remain one provider.

There are three lifetimes here. The workspace survives handoffs until task disposition. A candidate survives as long as a decision or investigation depends on it. A provider session is a disposable optimization for continuing an executor's understanding. Current Git candidate tags survive task cleanup, while ordinary live role/file inputs can be read at execution time. For auditable activities, record the resolved input versions at launch. Longer term, let evidence retention determine which candidate pins survive. Do not equate replaying an input with reproducing a stochastic answer.

Remote Git synchronization transports file contents. Project identity is currently scoped to a local common Git directory or directory path, and control records live in local SQLite databases. Dispatch ownership and provider sessions have their own locality. Federation will need explicit identity and delegated ownership. No distributed database is required to name these assumptions today.

## Naming and boundaries

Use **Servitor** for the product, **Servitor controller** for reconciliation, and **RSCLI** for this Linux implementation and its CLI. Recursive scheduling remains a useful primitive. It no longer describes the product as a whole. A stable command alias and better documentation can do more here than a repository rename.

Use **Work** for a durable obligation and **queue entry** for a dispatchable request. Use **visit** for one occurrence of a workflow state and **action** for the controller's recoverable operation at that visit. **Activity** is useful when discussing a purposeful unit of execution such as reviewing a candidate. Introduce a separate persisted Activity identity only when it answers a question the existing visit/action/execution links cannot. Reserve **run** for the scheduler and **attempt** for one provider invocation. A queue claim token currently persists until settlement, release or override. Calling it a time lease would promise expiry and fencing the implementation does not supply.

Describe decisions with a subject: approve a candidate, accept Work, admit a spec revision, publish a release. A reviewer is a role, a model adapter is an execution provider, and a workspace provider materializes and checkpoints a task. Semantic provider aliases are convenient project bindings. Avoid making a role, permission set and model interchangeable simply because one alias names them today.

The larger design's domains still serve a purpose. Telos owns normative records and their relation to evidence. Servitor owns execution and reconciliation. Techne is a natural home for reusable procedures such as the interview. Organon describes the capabilities that execute operations. Datum and Akeso distinguish learning from outcomes and operational integrity. These are responsibility boundaries. Create a new runtime component when there is an independently meaningful contract to implement. Likewise, keep the current component CLIs independently usable. A queue can dispatch arbitrary work without Telos, and Workflow can record operator-driven transitions without invoking a model.

## Decisions and discriminating tests

1. **Adopt the vocabulary and ownership model first.** Document what makes a spec effective, a workflow terminal, Work accepted and a release published. Record who or what can make each decision. Keep product status as a projection of those facts.
2. **Make evidence binding and effect replay explicit before generalizing integration.** Test an approved candidate against a moved base, a revised spec, and a lost publication receipt. In each case the system should explain which evidence still applies, who decided, and which side effects actually happened.
3. **Give composition a small durable contract.** Test interruption after creating a child but before acknowledging it, a failed or superseded prerequisite, an operator answer to an obsolete interview round, and deterministic recovery of the parent. Synthetic cases establish mechanism correctness. Natural projects establish whether decomposition was useful.
4. **Defer broad architectural commitments.** The current evidence supports a project-scoped runtime with independently usable Unix components. It does not choose a universal planning language, a distributed scheduler, a rewrite language, or an optimal decomposition policy. Measure decomposition by useful independence, cost, rework and delivered quality. Counting workers would reward the wrong behavior.

## Sources

- [RSCLI controller and workspace contracts](../servitor.md), [workflow examples](../workflow-examples/README.md), [controller](../../servitor), [Workflow](../../workflow), [Work Queue](../../queue), [Telos schema](../../lib/telos.sql), [project scope](../../lib/ProjectScope.pm).
- [Servitor ownership](https://github.com/RecursiveServitor/Servitor/blob/main/notes/servitor-daemon-boundaries.md), [workflow data and execution leases](https://github.com/RecursiveServitor/Servitor/blob/main/notes/workflow-data-and-execution-leases.md), [Work and Activity proposal](https://github.com/RecursiveServitor/Servitor/blob/main/datum/notes/work-activity-domain-model.md), [functional-execution research](https://github.com/RecursiveServitor/Servitor/blob/main/datum/notes/functional-execution-research.md).
- Private project evidence: [Tidepost candidate](https://github.com/RecursiveServitor/Tidepost/tree/afce3a7927434c69c5877e927c6af6a7d04f485c), [Night Relay release controller](https://github.com/RecursiveServitor/NightRelay/blob/v0.1.0/.recursive-servitor/operate), [Harbor plan](https://github.com/RecursiveServitor/HarborOfAsh/blob/f21edfe/PLAN.md) and [dispatcher](https://github.com/RecursiveServitor/HarborOfAsh/blob/f21edfe/.recursive-servitor/operate.mjs). Runtime transitions and acceptance records were read from Forge.
