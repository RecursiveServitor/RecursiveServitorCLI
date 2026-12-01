#!/bin/bash
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"
export PATH="$tmp:$root/bin:$PATH" XDG_STATE_HOME="$tmp/state" TEST_DIR="$tmp"
unset RECURSIVE_SERVITOR_CLI_RUN_ID RECURSIVE_SERVITOR_CLI_GENERATION RECURSIVE_SERVITOR_CLI_COUNTDOWN
unset RECURSIVE_SERVITOR_CLI_CODEX_FALLBACK
db=$XDG_STATE_HOME/recursiveservitorcli/runs.sqlite3
echo '1..4'
recursive-servitor monitor | grep -q 'No recorded runs'
[[ ! -e $db ]]
echo 'ok 1 - first read creates no database'
cat > at <<'SH'
#!/bin/sh
echo 'job 42 at some time' >&2
[ "$RECURSIVE_SERVITOR_CLI_GENERATION" != 2 ] || exit 0
exec /bin/sh
SH
cat > codex <<'SH'
#!/bin/sh
cat >/dev/null
echo "$RECURSIVE_SERVITOR_CLI_RUN_ID" > root-id
echo visible-output
recursive-servitor monitor "$RECURSIVE_SERVITOR_CLI_RUN_ID" > detail
recursive-servitor schedule codex "first child"
recursive-servitor schedule codex "second child"
recursive-servitor schedule --name "New task" codex "renamed"
recursive-servitor job true | recursive-servitor schedule codex --continue
SH
printf '#!/bin/sh\necho "42 tomorrow"\n' > atq
chmod +x at atq codex
recursive-servitor schedule --name "Review migrations" codex root 1 1 >/dev/null 2>receipt
grep -Fxq "recursive-servitor monitor $(cat root-id)" receipt
grep -q "Review migrations" detail
grep -q 'visible-output' detail
grep -q 'provider  codex' detail
! grep -q 'runner gone' detail || exit 1
echo 'ok 2 - active runner identity and live provider output'
recursive-servitor monitor > tree
grep -q 'Review migrations.*finished' tree
[[ $(grep -c 'Review migrations #2.*gen 2.*queued' tree) = 3 ]]
grep -q 'New task #1.*gen 2.*queued' tree
grep -q 'fork' tree
[[ $(sqlite3 "$db" 'select count(distinct root) from runs') = 1 ]]
[[ $(sqlite3 "$db" 'select count(*) from runs where at_id=42') = 5 ]]
echo 'ok 3 - finished root, queued siblings and submission receipts'
printf '#!/bin/sh\nexit 0\n' > atq
recursive-servitor monitor > tree
grep -q 'left queue, outcome unknown' tree
mkdir unrelated
(cd unrelated && recursive-servitor monitor) | grep -q 'No active runs'
echo 'ok 4 - missing queue entries and project isolation'
