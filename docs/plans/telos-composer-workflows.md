# Telos composer workflow triggers

**Status** · Implemented

The operator can choose which project workflow receives a new submission from the Telos composer. The bundled interview declares the same trigger as a custom workflow. Text stays in the editor when the operator chooses a workflow, attaches a node, or detaches it.

## Declare and select a trigger

Add a `triggers` array to version 1 workflow artifacts. A trigger has an ID unique within its artifact, an event name and version, an operator-facing label and prompt, and input bindings. Bindings map from the known fields of the versioned payload to initial workflow refs. Validate trigger IDs, payload fields, binding names, and attachment requirements when loading the artifact.

The bundled interview declares the following trigger. A custom workflow can choose its own label, prompt, and input names.

```json
{
  "triggers": [{
    "id": "intake",
    "event": "composer.submitted",
    "version": 1,
    "label": "Interview",
    "prompt": "What do you want to build?",
    "attachments": ["spec"],
    "inputs": {
      "brief": "text",
      "title": "title",
      "spec_id": "spec.id",
      "base_revision": "spec.revision",
      "base_body": "spec.body"
    }
  }]
}
```

`text` is the submitted text, preserved as entered. `title` comes from the pinned spec when attached and from the first line of the trimmed text otherwise, using the existing brief title limit. `spec.ref`, `spec.id`, `spec.revision`, `spec.body`, and `spec.obligations` are resolved from the exact published revision on the server. With no attachment, spec fields are absent. An empty `attachments` list allows unattached submissions only. A trigger that binds spec fields must declare support for spec attachments. Every composer trigger accepts unattached text and binds `text` to at least one workflow input.

`project.delivery_target` is available when the project authorizes approval-driven delivery. The bundled artifact binds it and uses `decision.delivery_review` with explicit ref names for the target, body and criteria. The decision previews those values together and pins their digest. The shared spec publication effect checks the decision and project authority before recording the approval, criteria and admission with the spec revision. Delivery then starts through the publication subscription.

For projects with approval-driven delivery, `project.interpreter_provider` carries the configured intake provider or planning provider. The bundled assessing stage reads it through `provider_ref`, which resolves from the instance's pinned initial refs and falls back to the stage's `provider`. Copies can remove the binding to choose a fixed provider.

An optional `entry_points.composer` in `.servitor/workflows.json` selects the project default by registry selection and trigger ID, for example `{"selection":"intake","trigger":"compose"}`. Resolve both IDs when loading configuration. Dispatcher and UI identify a trigger by this pair, so two installed copies of the same artifact can each appear. Discovery returns only eligible installed triggers, along with their labels, prompts, supported attachments and a revision token. Sort consistently by label, selection ID, and trigger ID. Disambiguate repeated labels with the selection ID.

## Composer routing and drafts

Show the selected workflow beside Send, including when there is only one choice. Keep the current workflow while the editor is open. The project default initializes a new editor. Changing the selection updates the destination and prompt immediately and carries the current text. Graph refreshes and newly opened decisions leave the selected destination, draft, and focus intact.

| Composer state | What Send does |
| --- | --- |
| No attachment | Starts the selected workflow through its declared trigger. |
| Published spec attached | Starts the selected workflow through its declared trigger with the exact spec revision. If the current trigger cannot accept a spec, show the attachment, explain the required selection, and disable Send until the operator selects a compatible trigger or detaches. |
| Text decision attached | Replies to the shown decision, choice, and visit through the existing decision API. The workflow picker gives way to the decision chip and prompt. Detaching restores the previous workflow selection. |
| Closed or superseded decision attached | Shows that the decision has closed and keeps the text available. The operator can detach it or explicitly choose another destination. |

Dragging a node and using its keyboard-accessible attach action have the same behavior. The chip names the action and node, opens the exact attached subject, and has an accessible × button. Detaching preserves the visible text as entered, including whitespace. Attaching carries nonempty editor text to the new destination without deleting any previously saved draft for it. If the editor is empty, the destination's saved draft can be restored. Keep overwritten or competing saved drafts available for explicit recovery by destination. Do not silently replace the visible text with a stored draft on detach. An approval or other button-only choice stays with its subject, and inspecting a node by itself leaves the editor unchanged.

Use the existing project and draft scoping. An acknowledgement clears only the submitted draft if its text and destination still match the acknowledged request. A later edit or destination change remains available. Keep the picker, chip, detach action and Send reachable by keyboard in a short or narrow viewport with the details panel open.

## Start and retry

Treat `composer.submitted` as a targeted start. A submission names one selection and trigger, its displayed revision token, a client operation ID, text, and any pinned spec ref. Use the existing same-origin write checks and validate the target, operator authority, attachment and text server-side. The durable acknowledgement identifies the operation, trigger, reserved workflow instance and its queue state. Show it as soon as it arrives, even if the graph refresh is delayed.

Use the composer submission record to pin the accepted payload, resolved refs, workflow definitions, effective policy and instance identity. Submission acceptance works while the controller is paused, stopped, or holding its step lock. A normal controller step installs the pinned definitions and starts the reserved instance. The pause continues to hold dispatch. A retry of an accepted operation returns the same instance identity and current queue state, even after configuration changes. A different payload under the same operation ID, a removed trigger, or a stale revision produces a conflict and leaves the draft available. A lost acknowledgement or interruption during workflow creation converges on one instance.

Publication subscriptions keep their existing fan-out behavior. A composer submission is delivered only to the explicitly selected trigger. A workflow it starts can publish a spec and other workflows can subscribe to that publication as usual.

## Compatibility

Use the bundled artifact when a project has no configured composer or brief default. When only `entry_points.brief` is configured, keep that selection as the composer default. Use its sole composer trigger when declared. For older brief artifacts, derive a compatibility trigger with the existing brief and revision input mapping. Require an explicit `entry_points.composer` if the brief selection declares several composer triggers. Validate an explicit default and show configuration errors in the composer. Existing receipt replay, in-flight interviews, decision visits, and direct CLI commands keep their existing contracts. New browser starts go through the trigger dispatcher for both bundled and project artifacts.

## Acceptance

1. Start a brief in an unconfigured project. Run the same browser scenario with a renamed copy of the bundled interview selected as default. Verify both start through `composer.submitted` and use the same decision and publication contracts.
2. Install two custom composer triggers and a publication-only workflow. Switch between the triggers with text entered and verify that only the chosen trigger starts with its declared input mapping. Verify the default and picker labels after reload.
3. Type before attaching a spec or a text decision. Attach by drag and by keyboard, edit while attached, and detach. Verify exact draft preservation, recovery of an existing destination draft, and restoration of the previous workflow selection. Repeat with an incompatible spec trigger, a closed visit, and a newer spec head while an older revision is attached.
4. Submit twice, drop the acknowledgement, and restart on either side of workflow creation. Verify one instance and the same receipt. Change or remove the selected trigger with an unsent draft and verify an explicit conflict and preserved text. Verify a retry of an already accepted operation still resolves to its original instance.
5. In a short and narrow viewport with details open, use the composer entirely by keyboard. Delay graph refresh and verify that acknowledgement releases the submit lock and that unrelated graph updates leave the editor intact.
