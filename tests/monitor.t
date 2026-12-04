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
echo '1..9'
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
recursive-servitor monitor --run-id "$RECURSIVE_SERVITOR_CLI_RUN_ID" > detail
recursive-servitor schedule codex "first child"
recursive-servitor schedule codex "second child"
recursive-servitor schedule --name "New task" codex "renamed"
recursive-servitor job --command true | recursive-servitor schedule --continue --provider codex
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
grep -q 'No active runs' tree
recursive-servitor monitor --all > tree
grep -q 'left queue, outcome unknown' tree
id=$(cat root-id)
sqlite3 "$db" "UPDATE runs SET state='provider', pid=$BASHPID, identity='old-identity' WHERE id='$id'"
recursive-servitor monitor | grep -q 'No active runs'
recursive-servitor monitor "$id" | grep 'runner gone, outcome unknown' >/dev/null
printf '#!/bin/sh\necho "42 tomorrow"\n' > atq
recursive-servitor monitor > tree
grep -q 'runner gone, outcome unknown' tree
grep -q 'New task #1.*queued' tree
mkdir unrelated
(cd unrelated && recursive-servitor monitor) | grep -q 'No active runs'
echo 'ok 4 - missing queue entries and project isolation'

git init -q main
git -C main -c user.name=test -c user.email=test@example.invalid commit -q --allow-empty -m base
git -C main worktree add -q --detach "../linked 'tree"
for dir in main "linked 'tree" unrelated; do
  (cd "$dir" && recursive-servitor schedule --name "$dir" codex task 2 0 >/dev/null 2>&1)
done
watch_view() {
  (cd "$1" && timeout 1 recursive-servitor monitor --watch) > view || [[ $? = 124 ]]
}
watch_view .
[[ $(grep -Ec 's    (Review migrations #2|New task #1)$' view) = 4 ]]
watch_view main
linked_id=$(sqlite3 "$db" "SELECT run FROM events WHERE state='name' AND detail='linked ''tree'")
(cd main && recursive-servitor monitor --run-id "${linked_id:0:8}") | grep -Fq "$linked_id"
(cd unrelated && recursive-servitor monitor --run-id "$linked_id") | grep -Fq "$linked_id"
grep -Fxq "$tmp/main" view
grep -Fxq "$tmp/linked 'tree" view
grep -Eq '^ID +STATE +GEN +UPDATED +RUN$' view
grep -Eq '^[0-9a-f]{8} +queued +2 +[0-9]+s +main #1$' view
grep -Fq "linked 'tree #1" view
grep -Fq 'main #1' view
! grep -Fq 'unrelated #1' view || exit 1
watch_view "linked 'tree"
grep -Fq "linked 'tree #1" view
! grep -Fq 'main #1' view || exit 1
echo 'ok 5 - main checkout watches linked worktrees and excludes unrelated projects'

mkdir roles
echo 'Inspect the migration.' > 'roles/db reviewer.md'
cat > codex <<'SH'
#!/bin/sh
set -eu
cat > "role-input-$RECURSIVE_SERVITOR_CLI_GENERATION"
if [ "$RECURSIVE_SERVITOR_CLI_COUNTDOWN" = 1 ]; then
  recursive-servitor schedule --reuse
fi
SH
recursive-servitor schedule --role 'roles/db reviewer.md' --provider codex --generation 3 --countdown 1
[[ $(grep -Fxc 'Inspect the migration.' role-input-4) = 1 ]]
recursive-servitor monitor --run-id "$(sqlite3 "$db" 'select id from runs where generation=4')" > role-detail
grep -Fq 'db reviewer #2' role-detail
grep -Fq '  role  roles/db reviewer.md' role-detail
for order in before after; do
  args=(--role 'roles/db reviewer.md' --name "$order")
  if [[ $order == before ]]; then args=(--name "$order" --role 'roles/db reviewer.md'); fi
  recursive-servitor schedule "${args[@]}" --provider codex --generation 3 --countdown 0 2>receipt
  id=$(awk '/^recursive-servitor monitor/{print $NF}' receipt)
  recursive-servitor monitor --run-id "$id" > role-detail
  grep -Fq '  role  roles/db reviewer.md' role-detail
done
recursive-servitor monitor --all > tree
for label in 'db reviewer' before after; do grep -Fq "$label #1" tree; done
echo 'ok 6 - role file supplies prompt and default label, reuse inherits, explicit name wins'

for state in failed rejected; do
  sqlite3 "$db" "UPDATE runs SET state='$state', updated=unixepoch() WHERE id='$linked_id'"
  (cd "linked 'tree" && recursive-servitor monitor) | grep -q "$state"
  sqlite3 "$db" "UPDATE runs SET updated=unixepoch()-300 WHERE id='$linked_id'"
  (cd "linked 'tree" && recursive-servitor monitor) | grep -q 'No active runs'
  (cd "linked 'tree" && recursive-servitor monitor --all) | grep -q "$state"
  recursive-servitor monitor --run-id "$linked_id" | grep "$state" >/dev/null
done
echo 'ok 7 - failed and rejected runs age out of the overview and remain in history'

export DETAIL_ID=$linked_id
script -qec 'stty rows 3 cols 42; timeout 3 recursive-servitor monitor --watch --run-id "$DETAIL_ID"' /dev/null > detail-tty || [[ $? = 124 ]]
perl -0777 -ne '
    die "detail scrolled" if /[\r\n]/;
    die "missing initial detail rows" unless /\e\[1;1H.*\e\[2;1H.*\e\[3;1H/;
    die "unchanged detail row repainted" unless (() = /\e\[3;1H/g) == 1;
    die "summary did not refresh" unless (() = /\e\[1;1H/g) >= 2;
' detail-tty
echo 'ok 8 - narrow run watch updates the summary without scrolling or repainting stable rows'

(
  sleep 0.4
  printf '\e[D'
  sleep 0.2
  printf '\e[C\e[B\r'
  sleep 0.4
  printf '\e'
  sleep 0.2
  printf q
) | script -qec 'stty rows 18 cols 150; exec timeout 8 recursive-servitor monitor --watch' /dev/null > interactive
grep -Fq '+ Review migrations #1' interactive
grep -Fq 'Esc back' interactive
grep -Fq 'Parent ' interactive
grep -Fq $'\e[75G\e[K| ' interactive
grep -Fq 'Enter inspect' interactive
echo 'ok 9 - terminal watch folds, expands, selects a child, inspects it and quits'
