#!/bin/bash
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"
export PATH="$tmp:$root/bin:$PATH" XDG_STATE_HOME="$tmp/state"
unset RECURSIVE_SERVITOR_CLI_RUN_ID RECURSIVE_SERVITOR_CLI_GENERATION RECURSIVE_SERVITOR_CLI_COUNTDOWN RECURSIVE_SERVITOR_CLI_CODEX_FALLBACK
printf '#!/bin/sh\nexec /bin/sh\n' > at
cat > codex <<'SH'
#!/bin/sh
set -eu
if [ "$RECURSIVE_SERVITOR_CLI_GENERATION" = 0 ] && [ "$RECURSIVE_SERVITOR_CLI_COUNTDOWN" = 1 ]; then
  cat > root-input
  printf 'common-updated\n' > 'common role.md'
  recursive-servitor schedule --reuse > inherited
  recursive-servitor schedule --reuse --file 'new data.md' > files-only
  recursive-servitor schedule --reuse --role 'other common.md' --role 'reviewer.md' > roles-only
  recursive-servitor schedule --reuse --role 'common role.md' --role 'reviewer.md' --file 'new data.md' --name custom > combined
  recursive-servitor job --command printf --arg job-result | recursive-servitor schedule --provider codex --continue > continued
else
  cat
fi
SH
chmod +x at codex
printf 'common-initial\n' > 'common role.md'
printf 'worker-role\n' > worker.md
printf 'other-common\n' > 'other common.md'
printf 'reviewer-role\n' > reviewer.md
printf 'old-data\n' > 'old data.md'
printf 'new-data\n' > 'new data.md'
echo '1..5'
recursive-servitor schedule --provider codex --role 'common role.md' --file 'old data.md' --role worker.md --generation 0 --countdown 1
has() { grep -Fxq "$2" "$1"; }
lacks() { if grep -Fxq "$2" "$1"; then return 1; fi; }
ordered() {
  local first second
  first=$(grep -Fnx "$2" "$1" | cut -d: -f1)
  second=$(grep -Fnx "$3" "$1" | cut -d: -f1)
  [[ $first -lt $second ]]
}
ordered root-input common-initial worker-role
has root-input old-data
has root-input 'Name: worker #1'
has root-input 'Role: worker.md'
echo 'ok 1 - multiple roles supply ordered instructions and the last role names the executor'
for file in inherited files-only continued; do
  ordered "$file" common-updated worker-role
  lacks "$file" common-initial
  has "$file" 'Name: worker #2'
  has "$file" 'Role: worker.md'
done
has inherited old-data
echo 'ok 2 - reuse and job continuations inherit every live role in order'
has files-only new-data
lacks files-only old-data
has continued old-data
has continued job-result
has continued 'Exit status: 0'
echo 'ok 3 - file replacement is independent of the inherited role list'
ordered roles-only other-common reviewer-role
lacks roles-only common-updated
lacks roles-only worker-role
has roles-only old-data
has roles-only 'Name: reviewer #1'
has roles-only 'Role: reviewer.md'
echo 'ok 4 - explicit roles replace the entire list, keeping ordinary files'
ordered combined common-updated reviewer-role
lacks combined worker-role
lacks combined old-data
has combined new-data
has combined 'Name: custom #1'
has combined 'Role: reviewer.md'
echo 'ok 5 - combined replacement respects an explicit name'
