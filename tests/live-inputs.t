#!/bin/bash
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"
export PATH="$tmp:$root/bin:$PATH" XDG_STATE_HOME="$tmp/state" QUEUE_DIR="$tmp/queue" TEST_DIR="$tmp"
unset RECURSIVE_SERVITOR_CLI_RUN_ID RECURSIVE_SERVITOR_CLI_GENERATION RECURSIVE_SERVITOR_CLI_COUNTDOWN RECURSIVE_SERVITOR_CLI_CODEX_FALLBACK
mkdir queue sub
cat > at <<'SH'
#!/bin/bash
set -eu
id=$RECURSIVE_SERVITOR_CLI_RUN_ID
export -p > "$QUEUE_DIR/$id.env"
pwd > "$QUEUE_DIR/$id.cwd"
cat > "$QUEUE_DIR/$id.script"
echo "$id" >> "$QUEUE_DIR/order"
echo 'job 42 at tomorrow' >&2
SH
cat > codex <<'SH'
#!/bin/sh
set -eu
cat > "$TEST_DIR/delivered-$RECURSIVE_SERVITOR_CLI_RUN_ID"
if [ "$RECURSIVE_SERVITOR_CLI_GENERATION" = 0 ] && [ "$RECURSIVE_SERVITOR_CLI_COUNTDOWN" = 2 ]; then
  cd "$TEST_DIR/sub"
  recursive-servitor schedule --reuse --prompt 'literal handoff' --file 'new notes'
  recursive-servitor job --command sh --arg -c --arg 'echo job-ran >> "$TEST_DIR/job-count"; echo immutable-job-output; exit 7' | recursive-servitor schedule --provider codex --continue
elif grep -Fq '[Job]' "$TEST_DIR/delivered-$RECURSIVE_SERVITOR_CLI_RUN_ID" && [ "$RECURSIVE_SERVITOR_CLI_COUNTDOWN" = 1 ]; then
  recursive-servitor schedule --reuse
fi
SH
chmod +x at codex
run_queued() (
  id=$1
  source "$QUEUE_DIR/$id.env"
  cd -- "$(cat "$QUEUE_DIR/$id.cwd")"
  exec /bin/sh "$QUEUE_DIR/$id.script"
)
echo '1..5'
printf 'role-before\n' > 'role instructions'
printf 'common-before\n' > common
printf 'notes-before\n' > 'sub/new notes'
recursive-servitor schedule --provider codex --generation 0 --countdown 2 --role 'role instructions' --file common --prompt 'literal task'
id=$(sed -n '1p' queue/order)
printf 'role-first\n' > 'role instructions'
printf 'common-first\n' > common
run_queued "$id"
grep -Fxq 'role-first' "delivered-$id"
grep -Fxq 'common-first' "delivered-$id"
! grep -Fq -- '-before' "delivered-$id" || exit 1
echo 'ok 1 - first turn resolves role and file contents only after queueing'
child=$(sed -n '2p' queue/order)
job=$(sed -n '3p' queue/order)
printf 'role-child\n' > 'role instructions'
printf 'common-child\n' > common
printf 'notes-child\n' > 'sub/new notes'
run_queued "$child"
sed '/^\[RecursiveServitorCLI\]/,$d' "delivered-$child" | sed '/^$/d' > body
printf '%s\n' 'literal task' "[File: $tmp/role instructions]" 'role-child' "[File: $tmp/common]" 'common-child' 'literal handoff' "[File: $tmp/sub/new notes]" 'notes-child' > expected
cmp expected body
echo 'ok 2 - reuse retains absolute paths, order and literals across cwd changes'
printf 'role-job\n' > 'role instructions'
run_queued "$job"
grep -Fxq role-job "delivered-$job"
grep -Fxq immutable-job-output "delivered-$job"
grep -Fxq 'Exit status: 7' "delivered-$job"
echo 'ok 3 - job continuation resolves current files and captures job evidence'
grandchild=$(sed -n '4p' queue/order)
printf 'role-grandchild\n' > 'role instructions'
run_queued "$grandchild"
grep -Fxq role-grandchild "delivered-$grandchild"
grep -Fxq immutable-job-output "delivered-$grandchild"
grep -Fxq 'Exit status: 7' "delivered-$grandchild"
[[ $(wc -l < job-count) = 1 ]]
echo 'ok 4 - descendants reload live files but inherit immutable job evidence'
printf 'remove-me\n' > missing
recursive-servitor schedule --provider codex --generation 0 --countdown 0 --file missing --prompt 'missing input'
missing_id=$(tail -n1 queue/order)
rm missing
rc=0
run_queued "$missing_id" 2>failure || rc=$?
[[ $rc = 2 && ! -e delivered-$missing_id ]]
grep -Fq "Cannot read required input file: $tmp/missing" failure
db=$XDG_STATE_HOME/recursiveservitorcli/runs.sqlite3
[[ $(sqlite3 "$db" "SELECT state FROM runs WHERE id='$missing_id'") = failed ]]
recovery=$(sed -n 's/^Input resolution failed. Recovery file: //p' failure)
grep -Fq "Cannot read required input file: $tmp/missing" "$recovery"
echo 'ok 5 - missing live input fails explicitly without invoking the provider'
