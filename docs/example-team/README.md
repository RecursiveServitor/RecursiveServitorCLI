# A small delivery team

Try this in a disposable Git repository. The example task is to change one line in a CLI and add a regression check. One chain takes it from scoping through implementation, independent review, and local integration. Each executor hands the next one a specific commit and a short acceptance criterion.

## Provider setup

A role file supplies instructions. A provider name selects an executable from the project's `.servitor/providers/` or the ServitorCLI installation. These aliases call bundled adapters. You can change their mappings independently of the role files.

| Provider | Example adapter | When to use it |
| --- | --- | --- |
| `orchestrator` | `codex-astra-high` | Scope the change and choose the worker |
| `worker` | `codex-sol-medium` | Routine implementation |
| `worker-high` | `codex-astra-high` | Implementation with a difficult design or debugging decision |
| `reviewer` | `codex-sol-medium` | Independent review of the proposed commit |
| `integrator` | `codex-sol-medium` | Apply an accepted commit to the target branch |

From a shell with the ServitorCLI checkout's `bin` on PATH and its provider CLI configured for unattended use, create the example project and its provider aliases.

```sh
export SERVITOR_ROOT="$(dirname "$(dirname "$(realpath "$(command -v servitor)")")")"
export TEAM_REPO="$(mktemp -d)"
cd "$TEAM_REPO"
git init -q -b main
mkdir -p .servitor/providers
provider_alias() {
  printf '#!/bin/sh\nexec "$SERVITOR_BUILTIN_PROVIDERS/%s" "$@"\n' "$2" > ".servitor/providers/$1"
  chmod +x ".servitor/providers/$1"
}
provider_alias orchestrator codex-astra-high
provider_alias worker codex-sol-medium
provider_alias worker-high codex-astra-high
provider_alias reviewer codex-sol-medium
provider_alias integrator codex-sol-medium
```

## Run the example

```sh
export TEAM_ROLES="$SERVITOR_ROOT/docs/example-team/roles"
cd "$TEAM_REPO"
printf '#!/bin/sh\necho hello\n' > greet
chmod +x greet
git add greet
git config user.name 'Example team'
git config user.email example@localhost
git commit -qm 'Add greeting'
servitor schedule --provider orchestrator \
  --role "$TEAM_ROLES/common.md" --role "$TEAM_ROLES/orchestrator.md" \
  --generation 1 --countdown 5 \
  --prompt 'Change ./greet to print hello, team on one line. Add a shell regression check and integrate the reviewed change into local main.'
servitor monitor --watch
```

The scheduler passes the exported paths to queued runs. The countdown leaves room for the worker and its test continuation, the reviewer, the integrator, and a final test continuation. A rejection ends this example chain with a finding the operator can act on.

For another project, keep the role files at a stable path, set `TEAM_REPO` to its main checkout, and replace the root prompt. Start each role handoff with the common file followed by the new role. Use `--continue` for job results so the same role receives the output and exit status.
