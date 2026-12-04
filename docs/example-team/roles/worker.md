Create a dedicated worktree and branch from the supplied base. Implement the change and regression check, and commit them together. From that worktree, submit the check as a build-test job with a continuation on the worker provider named in your assignment.

When the continuation receives the job result, inspect its exit status. On success, queue the reviewer using common.md and reviewer.md. Pass the original criterion, target branch, base and candidate commit IDs, candidate worktree, check command and result. End after that handoff.
