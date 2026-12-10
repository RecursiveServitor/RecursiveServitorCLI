# Servitor architecture plan

[Implementation and live validation](../reviews/architecture-validation-2026-12-09.md)

**Goal.** After a project changes or a run is interrupted, Servitor can identify what was authorized, what actually happened, which evidence still applies, and the next legal step. Deliver this incrementally in ServitorCLI. Each milestone below ends with an independently useful result.

**Starting point.** Tidepost exercised review and rework. Night Relay exercised publication and acceptance. Harbor of Ash exercised plan-driven dispatch, but its planner chose a single task. Those runs supply regression examples. Sibling integration, ambiguous external effects, and recovery of a partially acknowledged child launch need deliberate fixtures. See the [architecture review](../reviews/architecture-2026-12-09.md).

## 1. Settle the vocabulary using real histories

Produce a short domain contract in the repo. For each consequential fact, name its subject, the component that records it, the authority that may decide it, and the record that proves it. Use these proposed boundaries as the starting point:

| Fact | Owning record |
| --- | --- |
| A specification revision is effective and a Work revision has criteria | Telos |
| A named transition occurred on a particular visit | Workflow instance history |
| A dispatch is claimed | Queue entry and claim token |
| An executor was invoked | Scheduler run and provider attempt |
| An obligation was accepted | Telos acceptance with authority, rationale and evidence |
| An external target changed | Effect receipt identifying target and resulting revision |

Use *Servitor* for the product, *controller* for reconciliation and *ServitorCLI* for this implementation. Keep Work, visit, controller action, run, attempt and session distinct. Resolve ambiguities with example histories before creating new identities or renaming commands.

**Exit case:** From Tidepost's records, explain how the workflow finished with an integrated candidate, open Work, and no release. From Night Relay's records, identify exactly what connected those three decisions. The contract should handle both projects without a game-specific exception.

## 2. Bind decisions to their evidence

Start with candidate approval and integration. Specify the minimum recorded relationship between the decision, its subject revision, the applicable Work/spec revision, its supporting evidence, and the deciding actor or policy. Resolve those references at the decision boundary. Preserve prose for findings, rationale and criteria. Implement the contract in one existing delivery path, using its current receipts wherever they already carry the facts.

Project policy decides whether a particular check is sufficient and when evidence transfers. Define the transfer explicitly if the subject changes. Older records should remain inspectable with their actual level of provenance.

**Exit cases:**

- Two approved candidates share a base. The first integrates. The second merges cleanly into a new revision. History distinguishes both candidate approvals from the decision admitting the combined result and identifies the basis for that decision.
- A spec is revised during implementation. Earlier results still identify the old spec. The next decision records whether they apply to the revised obligation, with reasons.
- Rework replaces a candidate. The earlier test report remains available, and supplying it as evidence for the replacement requires an explicit applicability decision or a new test.

## 3. Define recovery at the external effect boundary

Use Git branch movement and release publication as the first two effects. For each, document the intended target and value, precondition, stable operation identity, observable success, and safe retry behavior. Persist intent before the effect. On restart, use the destination's observable state to recover the receipt when possible. Specify how a genuinely uncertain result is recorded and who can resolve it.

**Exit case:** Interrupt before publication, after remote success but before saving the receipt, and after the receipt but before advancing Workflow. Replay reaches the correct state in all three cases. A target occupied by a different revision surfaces a conflict and preserves that revision. Include an adapter fixture with an unobservable result to exercise the uncertainty path.

## 4. Extract durable workflow composition

Start from Harbor's dispatcher. Give a parent visit a stable request identity for starting a child and a recorded condition describing the result it awaits. Recovering a repeated request returns the same child. Persist the child outcome that satisfied the parent, including its subject revision where applicable. A suspended parent consumes no executor session.

Keep the project's planning judgment in the project. Its plan specifies which outcomes are prerequisites. Queue dependencies continue to govern individual dispatches. Support one child first, then several children and a join. Use the same visit identity discipline for externally supplied decisions, including an answer to a Telos interview round. Interaction design is a separate workstream.

**Exit cases:** Interrupt after creating the child and before acknowledging it. Deliver its completion twice. Supersede a parent while its child is running. Fail one prerequisite while independent work remains ready. Deliver an answer for an earlier interview round. In each case the history identifies the disposition, independent work can proceed, and the parent advances at most once for that visit.

## 5. Prove the pieces compose, then run an open-ended project

Replace the recoverable launch/join bookkeeping in a Harbor-style project with the new contract. Keep its planner, release criteria, merge strategy and publisher as project policy. Run deterministic fixtures for sibling edits, conflict and rework, changed integration base, and controller restart. Use the three game histories to check that common single-task deliveries remain straightforward.

Then run a fresh project from a product brief that leaves decomposition to its planner. Compare the stated dependency rationale with actual execution intervals, review findings, integration rework, cost where available, and delivered quality. Report concurrency only when the records establish overlap. A coherent single-task plan is a valid result.

**Exit case:** A reader can trace a released revision back through admission, evidence, candidate, Work and spec, and reconstruct any child handoffs after restart. Identify which project-specific controller code disappeared and which decisions still properly belong to the project.

## Sequence

Start with the Tidepost and Night Relay ownership walkthroughs. Use their differences to settle the terms in milestone 1. Evidence binding comes next because effect recovery and child completion both need an unambiguous subject. Once that contract is settled, effect recovery and child composition can be developed independently. Bring them together in milestone 5. Record a design decision when an acceptance case exposes a real choice, with the alternatives and the example that distinguished them.

See the [agent ergonomics plan](agent-ergonomics.md) for dispatch receipts, command outcomes, and recovery from an agent’s perspective.

See the [tag-based role binding spec](roles-from-tags.md) for role selection, instruction pinning, and reassignment.

See the [intent-to-delivery spec](intent-to-delivery.md) for automatic planning after proposal approval.

See the [project workflows spec](project-workflows.md) for reusable delivery operations, publication subscriptions, and operator decisions in the canvas.
