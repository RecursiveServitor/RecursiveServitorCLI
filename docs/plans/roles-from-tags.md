# Role instructions from task and activity tags

**Status** · Implemented. See the [operator guide](../servitor.md#roles-from-tags).

Servitor resolves role instructions from durable task and activity tags when it prepares an activity. It pins the ordered instructions before any executor can start. Resume and reassignment use that same bundle, including when a different provider or a fresh session runs the work.

A role supplies instructions. Workflow defines the legal transitions, policy selects the provider or local executable, and the activity records what was dispatched. Role selection grants no permissions and has no effect on which Workflow transitions a caller can apply. [Ownership contract](../ownership.md) · [Controller contract](../servitor.md#policy-and-executor-contract)

## Tags and selection

| Source | Owner | Meaning |
| --- | --- | --- |
| Task tags | Pinned Telos Work revision | Default role for activities on this Work |
| Activity tags | Pinned policy for the Workflow visit or durable dispatch record | Role for this particular activity, such as implementation or review |
| Provider | Dispatch policy or authorized reassignment | Adapter or executable that runs the activity |

Task tags are part of the task revision. Creating Work can supply a tag set. Revising Work can replace or clear the set, and omitting tags inherits the previous set. Work from before this feature has an empty set. A tag change takes effect on activities bound to the new revision. For controller-managed activities, the existing stage `tags` array supplies activity tags. Activities without a Work reference have only activity tags. Queue records can continue to carry their existing tags for filtering. Reading or modifying a queue projection does not retag the owning task or activity.

Add optional `role_bindings` to project policy. For example, a FinanceFlow task might have a `financeflow` task tag and a `backend` task tag. Its review activity has `reviewer`.

```json
{
  "role_bindings": {
    "common": ["roles/common.md"],
    "rules": [
      {"scope": "activity", "all": ["reviewer"], "files": ["roles/reviewer.md"]},
      {"scope": "activity", "all": ["integrator"], "files": ["roles/integrator.md"]},
      {"scope": "task", "all": ["financeflow", "backend"], "files": ["roles/worker.md"]}
    ]
  }
}
```

1. Match each rule against the tag set named by its `scope`. Every tag in `all` must be present. Tag matching is exact and case-sensitive.
2. Select the first matching activity rule in policy order. If none matches, select the first matching task rule. A compound rule is more specific only if policy puts it first.
3. Build the bundle from `common` followed by the selected rule's `files`, preserving file order. If no rule matches, use `common` alone. When the bundle is empty, the normal stage prompt and request still suffice.

Activity precedence lets review reuse the task context while receiving reviewer instructions, without loading the task's default worker instructions. Unrelated tags stay available to the activity and queue. Common instructions are included once per bundle. Provider names and tag values never become file paths. Validate the rule shape and require nonempty tag selectors and file lists.

## Pin and deliver the bundle

1. **Resolve on preparation.** Use the exact Work revision and activity tags associated with the dispatch. Use the policy snapshot already pinned to the Workflow instance. Read the selected files relative to the project checkout used by the controller, before switching to a task workspace. Paths must resolve to regular, readable files inside that checkout. A missing, unreadable, or invalid selected file produces an inspectable preparation blocker before launch. The operator can correct the file and retry preparation while there is no pinned bundle.
2. **Persist before launch.** Record the task revision, activity or visit identity, both tag sets, selected rule, policy digest, and the ordered files with their project-relative paths and content digests. Retain the exact selected bytes alongside the manifest in durable activity storage. Derive a bundle digest from the ordered paths and digests, including an explicit representation for an empty bundle. Commit the binding with preparation. If the controller crashes, recover the committed bundle or prepare again if no binding was committed. A committed bundle whose bytes are missing or fail verification blocks dispatch. Source files can no longer substitute for those bytes.
3. **Deliver through the existing execution path.** For scheduled providers, pass the immutable bundle through the scheduler’s pinned-role input. Preserve the final role as the scheduler's primary role. For local executors, expose the same ordered roles in the structured request, including their contents. Preserve the stage prompt and current structured Work, visit, and outcome contract in both paths. Adapters only materialize the supplied bundle. They never select a role from a provider name or reconstruct it from session history.
4. **Expose the receipt.** Activity inspection shows both tag sets, the selected rule or common-only result, the relative paths and digests, and the bundle digest. Execution receipts link to that digest so an agent can verify which instructions were sent. The task revision owns its tags and the activity owns the resolved bundle. Queue claims, provider attempts, session handles, and checkout paths belong to execution.

## Stable prompt assembly

Treat tags as sets. Rule precedence comes from policy order and role composition comes from the ordered file lists. Preserve the selected files' bytes and use deterministic section delimiters.

For role-bound scheduled activities, render the Servitor-supplied prompt in this order.

1. Common role instructions, in policy order.
2. Selected role instructions, in rule order.
3. Stage prompt, followed by the structured request, work-specific evidence, and scheduler footer.

Label roles with their stable project-relative paths. Keep run, action and attempt IDs, tag dumps, timestamps, bundle digests, and absolute snapshot paths out of the role prefix. The same bundle should produce byte-identical role text across tasks, retries, and reassignments. Two different role bundles with the same common instructions should share that common prefix. Keep the existing renderer for direct scheduler calls and workflows without role bindings.

Verify the prefix at the scheduler-to-provider boundary. Provider-added messages, schemas, and cache behavior can affect cache reuse independently of the prompt text Servitor supplies.

## Resume, reassignment, and new activities

| Event | Instructions |
| --- | --- |
| Retry, controller restart, resume, or reassign the same activity | Replay the saved ordered bytes and digest. A new claim, executor, or provider attempt leaves the activity binding intact. |
| Provider session can resume | Supply the pinned bundle again along with the current request and evidence. Reuse a session only with a compatible provider and the same bundle digest. |
| Session is unavailable, the provider changes, or the bundle differs from the earlier session | Start a fresh session with the applicable pinned bundle and durable work context. A different bundle is possible on a new activity. |
| New Workflow visit or new activity | Resolve its own bundle once at preparation, using that visit's tags and pinned policy. It can select a different role on the same Work. |
| Change instructions for work already dispatched | Record an explicit successor activity or visit. Preserve the old binding and its evidence. Use the normal cancellation or settlement rules for any active attempt. |

Reassignment follows the same continuation semantics as resume. The operator stops an in-flight scheduled run before reassignment. A local activity can be reassigned before executor entry or after a durable executor error. Fence the outgoing attempt before the incoming attempt can publish. Issue a new ownership token and carry forward the same activity identity, role bundle, durable inputs, and any prior evidence or checkpoints. Only the current owner can publish or settle the activity. The receiving executor can continue without the former executor's session. Changes to live files, task tags, or policy on disk do not silently alter a pinned activity.

## Compatibility and rollout

Start with controller-managed scheduled and local executors, reusing the existing Work revision, Workflow visit, and controller preparation records. Leave direct `servitor schedule --role` and its existing inheritance behavior available to role chains such as FinanceFlow's. Projects without `role_bindings` retain their existing prompt, dispatch, and resume behavior. Existing in-flight activity records without a bundle keep the behavior they started with. Enable role resolution for new activity preparations under a policy that declares the mapping.

## Acceptance cases

1. A tagged task with an untagged activity receives common plus worker instructions. On the same task, a `reviewer` activity receives common plus reviewer instructions. Verify the selected rule, file order, and bundle digest in both receipts.
2. Tag order and duplicate tag inputs do not change selection. When two rules at the same scope match, policy order decides. An unmatched activity can fall back to task tags. An activity with neither match receives common instructions only.
3. Interrupt after the bundle is persisted and before launch. Edit or delete the original role files, restart, and resume. The captured bytes and digest are identical. Repeat with a same-provider resumed session and with a fresh session.
4. Reassign an unfinished activity to a different executor or provider. The new attempt receives the same instructions and prior durable evidence, while the stale claim cannot settle the reassigned activity.
5. Advance worker Work to a review visit. The reviewer gets its own bundle and a fresh session when that digest differs from the prior one. The worker's bundle and receipts remain inspectable.
6. Force a missing file during preparation and then repair it. Verify the visible blocker, the absence of a pre-repair launch, and successful preparation afterward. Separately remove or corrupt a pinned copy and verify that the controller blocks instead of substituting current source files.
7. Run an existing direct role chain, a policy with no binding configuration, and an in-flight legacy action. Their existing behavior continues. Run scheduled and local adapters on the same mapping and compare their delivered instructions, order, and recorded digest.
8. Render the same bundle for two different activities with different IDs, Work content, evidence, and snapshot directories. Compare the role prefix byte for byte. Render a different role in the same project and verify that the common prefix remains identical. Capture the prompt at the scheduler-to-provider boundary.
