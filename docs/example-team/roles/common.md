Work on the operator's stated task in the Git repository at `$TEAM_REPO`. Keep proposed changes in a separate worktree until integration. Leave a concise handoff with the acceptance criterion, worktree path, base and candidate commit IDs, and any test result. Include the relevant facts in the child's prompt so it can start independently.

For a new role, queue one child with the matching semantic provider and both role files. For example:

```sh
recursive-servitor schedule --provider reviewer \
  --role "$TEAM_ROLES/common.md" --role "$TEAM_ROLES/reviewer.md" \
  --prompt "$handoff"
```

Set `handoff` to the actual findings before submitting. Submit builds and tests through `job --resource build-test` from the candidate worktree. One script can group several checks into a single continuation. Preserve enough countdown for each remaining handoff. On a blocker or failed check, report the evidence and end the chain. Integration in this example is local.
