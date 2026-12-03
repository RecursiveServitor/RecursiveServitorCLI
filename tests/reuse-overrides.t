#!/bin/bash
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"
export PATH="$tmp:$root/bin:$PATH" XDG_STATE_HOME="$tmp/state" TEST_DIR="$tmp"
unset RECURSIVE_SERVITOR_CLI_RUN_ID RECURSIVE_SERVITOR_CLI_GENERATION RECURSIVE_SERVITOR_CLI_COUNTDOWN RECURSIVE_SERVITOR_CLI_CODEX_FALLBACK
printf '#!/bin/sh\nexec /bin/sh\n' > at
cat > codex <<'SH'
#!/bin/sh
set -eu
case "$RECURSIVE_SERVITOR_CLI_GENERATION:$RECURSIVE_SERVITOR_CLI_COUNTDOWN" in
  0:3)
    cat > root-input
    recursive-servitor schedule --reuse --role 'new role.md' > role-only
    recursive-servitor schedule --reuse --file 'new file' --file second > files-only
    recursive-servitor schedule --reuse --provider copilot > provider-only
    recursive-servitor schedule --reuse --provider copilot --role 'new role.md' --file 'new file' --prompt handoff > combined
    recursive-servitor job --command printf --arg job-evidence | recursive-servitor schedule --provider codex --continue > job-then-reuse
    ;;
  1:2)
    cat > "child-$RECURSIVE_SERVITOR_CLI_RUN_ID"
    cat "child-$RECURSIVE_SERVITOR_CLI_RUN_ID"
    if grep -Fxq job-evidence "child-$RECURSIVE_SERVITOR_CLI_RUN_ID"; then
      recursive-servitor schedule --reuse --role 'new role.md' --file second --prompt post-job > after-job
    elif grep -Fxq new-file "child-$RECURSIVE_SERVITOR_CLI_RUN_ID"; then
      recursive-servitor schedule --reuse --file 'new file' --file second > repeated
    fi
    ;;
  *) cat ;;
esac
SH
cat > copilot <<'SH'
#!/bin/sh
printf 'provider-copilot\n'
cat
SH
chmod +x at codex copilot
printf 'original-role\n' > 'old role.md'
printf 'new-role\n' > 'new role.md'
printf 'old-file\n' > 'old file'
printf 'new-file\n' > 'new file'
printf 'second-file\n' > second
echo '1..6'
recursive-servitor schedule --provider codex --role 'old role.md' --file 'old file' --prompt initial-task --generation 0 --countdown 3
has() { grep -Fxq "$2" "$1"; }
lacks() { if grep -Fxq "$2" "$1"; then return 1; fi; }
has role-only initial-task
has role-only new-role
has role-only old-file
lacks role-only original-role
has role-only 'Name: new role #1'
has role-only 'Role: new role.md'
echo 'ok 1 - role replacement retains ordinary files and updates identity'
has files-only original-role
has files-only new-file
has files-only second-file
lacks files-only old-file
has files-only 'Name: old role #2'
has files-only 'Role: old role.md'
echo 'ok 2 - ordinary file replacement retains role and naming sequence'
has provider-only provider-copilot
has provider-only original-role
has provider-only old-file
has provider-only initial-task
echo 'ok 3 - provider override preserves all task inputs'
for value in provider-copilot new-role new-file initial-task handoff; do has combined "$value"; done
for value in original-role old-file second-file; do lacks combined "$value"; done
has combined 'Role: new role.md'
echo 'ok 4 - simultaneous overrides preserve literal task and handoff'
[[ $(grep -Fxc new-file repeated) = 1 ]]
[[ $(grep -Fxc second-file repeated) = 1 ]]
has repeated original-role
lacks repeated old-file
for value in new-role second-file job-evidence 'Exit status: 0' post-job initial-task; do has after-job "$value"; done
lacks after-job original-role
lacks after-job old-file
echo 'ok 5 - repeated replacement does not accumulate files and job evidence survives'
export RECURSIVE_SERVITOR_CLI_GENERATION=1 RECURSIVE_SERVITOR_CLI_COUNTDOWN=2
export RECURSIVE_SERVITOR_CLI_CALLER_PROMPT="$tmp/legacy-prompt" RECURSIVE_SERVITOR_CLI_WORKER="$root/providers/codex"
printf 'legacy literal\n' > legacy-prompt
for args in role file; do
  if recursive-servitor schedule --reuse "--$args" 'new role.md' > legacy-output 2> legacy-error; then exit 1; fi
  grep -Fq 'legacy input snapshot' legacy-error
done
export RECURSIVE_SERVITOR_CLI_CALLER_MANIFEST="$tmp/legacy-manifest"
printf 'literal %s\n' "$(printf 'legacy literal\n' | base64 -w0)" > legacy-manifest
for args in role file; do
  if recursive-servitor schedule --reuse "--$args" 'new role.md' > legacy-output 2> legacy-error; then exit 1; fi
  grep -Fq 'legacy input manifest' legacy-error
done
recursive-servitor schedule --reuse --provider copilot --countdown 0 > legacy-output
has legacy-output legacy-literal || has legacy-output 'legacy literal'
has legacy-output provider-copilot
echo 'ok 6 - legacy input can be inherited but cannot be ambiguously replaced'
