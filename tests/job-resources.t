#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"
export PATH="$tmp:$root/bin:$PATH"
export XDG_STATE_HOME="$tmp/state" QUEUE_DIR="$tmp/queue" TEST_DIR="$tmp"
export RECURSIVE_SERVITOR_CLI_GENERATION=0 RECURSIVE_SERVITOR_CLI_COUNTDOWN=3
export RECURSIVE_SERVITOR_CLI_CALLER_PROMPT="$tmp/parent-prompt"
export RECURSIVE_SERVITOR_CLI_WORKER="$root/providers/codex"
unset RECURSIVE_SERVITOR_CLI_RUN_ID RECURSIVE_SERVITOR_CLI_CALLER_MANIFEST
mkdir queue
printf 'parent task\n' > "$RECURSIVE_SERVITOR_CLI_CALLER_PROMPT"
cat > at <<'SH'
#!/bin/bash
set -eu
id=$RECURSIVE_SERVITOR_CLI_RUN_ID
export -p > "$QUEUE_DIR/$id.env"
pwd > "$QUEUE_DIR/$id.cwd"
cat > "$QUEUE_DIR/$id.script"
printf '%s\n' "$id" >> "$QUEUE_DIR/order"
n=$(wc -l < "$QUEUE_DIR/order")
echo "job $n at tomorrow" >&2
SH
cat > codex <<'SH'
#!/bin/sh
[ -z "${RECURSIVE_SERVITOR_CLI_JOB_LIVE_LOG+x}" ] || exit 92
cat > "$TEST_DIR/provider-$RECURSIVE_SERVITOR_CLI_RUN_ID"
SH
chmod +x at codex

run_queued() (
  id=$1
  source "$QUEUE_DIR/$id.env"
  cd -- "$(cat "$QUEUE_DIR/$id.cwd")"
  exec /bin/sh "$QUEUE_DIR/$id.script"
)

echo '1..16'
if recursive-servitor job --resource unknown --command true >/dev/null 2>unknown-error; then
  echo 'unknown resource unexpectedly accepted' >&2
  exit 1
fi
grep -Fq "Unknown resource class 'unknown'" unknown-error
echo 'ok 1 - unsupported resource classes are rejected'

resource_command='if ! mkdir "$TEST_DIR/active"; then echo overlap >> "$TEST_DIR/overlap"; exit 91; fi; echo start >> "$TEST_DIR/events"; sleep 0.6; echo end >> "$TEST_DIR/events"; rmdir "$TEST_DIR/active"'
unlocked_command='if [ -d "$TEST_DIR/active" ]; then echo ran-during-lock > "$TEST_DIR/unlocked-marker"; else echo ran-after-lock > "$TEST_DIR/unlocked-marker"; fi'
recursive-servitor job --resource build-test --command /bin/bash --arg -c --arg "$resource_command" | recursive-servitor schedule --provider codex --continue --at now >/dev/null 2>first-receipt
first=$(sed -n 's/^recursive-servitor monitor //p' first-receipt)
recursive-servitor job --resource build-test --command /bin/bash --arg -c --arg "$resource_command" | recursive-servitor schedule --provider codex --continue --at now >/dev/null 2>second-receipt
second=$(sed -n 's/^recursive-servitor monitor //p' second-receipt)
recursive-servitor job --command /bin/bash --arg -c --arg "$unlocked_command" | recursive-servitor schedule --provider codex --continue --at now >/dev/null 2>unlocked-receipt
unlocked=$(sed -n 's/^recursive-servitor monitor //p' unlocked-receipt)
[[ -n $first && -n $second && -n $unlocked ]]
recursive-servitor job --resource build-test --command /bin/bash | recursive-servitor schedule --provider codex --continue --at now >/dev/null 2>no-args-receipt
no_args=$(sed -n 's/^recursive-servitor monitor //p' no-args-receipt)
run_queued "$no_args" > no-args-run.out 2>&1
grep -Fxq 'Exit status: 0' "provider-$no_args"
echo 'ok 2 - named jobs with no arguments do not acquire a spurious empty argument'
echo 'ok 3 - job resource metadata survives the NUL-delimited continuation handoff'

run_queued "$first" > first-run.out 2>&1 &
first_pid=$!
for ((i=0; i<100; i++)); do
  [[ -d active ]] && break
  sleep 0.02
done
[[ -d active ]] || { echo 'first resource job never entered its critical section' >&2; exit 1; }
db=$XDG_STATE_HOME/recursiveservitorcli/runs.sqlite3
runner_pid=$(sqlite3 "$db" "SELECT pid FROM runs WHERE id='$first'")
runner_identity=$(sqlite3 "$db" "SELECT identity FROM runs WHERE id='$first'")
[[ $runner_pid =~ ^[0-9]+$ && -n $runner_identity ]]
echo 'ok 4 - resource job records a verifiable runner PID and process identity'
run_queued "$second" > second-run.out 2>&1 &
second_pid=$!
run_queued "$unlocked" > unlocked-run.out 2>&1
wait "$first_pid"
wait "$second_pid"
[[ ! -e overlap ]]
[[ $(wc -l < events) = 4 ]]
[[ $(sed -n '1p' events) = start && $(sed -n '2p' events) = end ]]
[[ $(sed -n '3p' events) = start && $(sed -n '4p' events) = end ]]
echo 'ok 5 - build-test jobs share one exclusive lock across concurrent runners'

grep -Fxq ran-during-lock unlocked-marker
grep -Fxq 'Exit status: 0' "provider-$unlocked"
recursive-servitor monitor --run-id "$unlocked" | grep '  job_exit  0$' >/dev/null
! grep -Fq 'Resource: build-test' "provider-$unlocked"
db=$XDG_STATE_HOME/recursiveservitorcli/runs.sqlite3
for id in "$first" "$second"; do
  grep -Fq 'Resource: build-test' "provider-$id"
  grep -Eq '^Queue wait: [0-9]+ ms$' "provider-$id"
  grep -Eq '^Execution time: [0-9]+ ms$' "provider-$id"
  grep -Fxq 'Exit status: 0' "provider-$id"
  states=$(sqlite3 "$db" "SELECT group_concat(state, ',') FROM (SELECT state FROM events WHERE run='$id' AND state IN ('resource_wait','resource_acquired','job') ORDER BY rowid);")
  [[ $states == resource_wait,resource_acquired,job ]]
done
[[ $(sqlite3 "$db" "SELECT count(*) FROM events WHERE run='$unlocked' AND state LIKE 'resource_%';") = 0 ]]
echo 'ok 6 - queue wait and execution time are captured separately; monitor records admission transitions'
grep -Fq 'Resource: none' "provider-$unlocked"
grep -Fxq 'Exit status: 0' "provider-$unlocked"
echo 'ok 7 - unclassified jobs bypass the build-test queue and retain normal continuation behavior'

stop_command='echo started > "$TEST_DIR/stoppable-started"; exec sleep 30'
recursive-servitor job --resource build-test --command /bin/bash --arg -c --arg "$stop_command" | recursive-servitor schedule --provider codex --continue --at now >/dev/null 2>stoppable-receipt
stoppable=$(sed -n 's/^recursive-servitor monitor //p' stoppable-receipt)
run_queued "$stoppable" > stoppable-run.out 2>&1 &
stoppable_pid=$!
for ((i=0; i<100; i++)); do
  [[ -f stoppable-started ]] && break
  sleep 0.02
done
[[ -f stoppable-started ]]
runner_pid=$(sqlite3 "$db" "SELECT pid FROM runs WHERE id='$stoppable'")
runner_identity=$(sqlite3 "$db" "SELECT identity FROM runs WHERE id='$stoppable'")
[[ $runner_pid =~ ^[0-9]+$ && -n $runner_identity ]]
recursive-servitor stop --run-id "$stoppable"
wait "$stoppable_pid" || true
[[ $(sqlite3 "$db" "SELECT state FROM runs WHERE id='$stoppable'") = stopped ]]
echo 'ok 8 - resource runner can be stopped by its recorded PID and releases its lock'

before=$(wc -l < queue/order)
{ recursive-servitor job true; recursive-servitor job --command false; } > combined
if recursive-servitor schedule --provider codex --continue < combined 2>error; then exit 1; fi
grep -Fq 'exactly one job' error
[[ $(wc -l < queue/order) = "$before" ]]
echo 'ok 9 - concatenated positional and named submissions fail before queueing'

for format in counted v1 raw; do
  argv=(printf '<%s>\n' '' 'two words' RECURSIVE_SERVITOR_CLI_JOB_V2)
  case $format in
    counted) recursive-servitor job "${argv[@]}" > payload ;;
    v1) printf '%s\0' RECURSIVE_SERVITOR_CLI_JOB_V1 none "${argv[@]}" > payload ;;
    raw) printf '%s\0' "${argv[@]}" > payload ;;
  esac
  recursive-servitor schedule --provider codex --continue < payload 2>receipt
  id=$(tail -n1 queue/order)
  run_queued "$id"
  for value in '<>' '<two words>' '<RECURSIVE_SERVITOR_CLI_JOB_V2>'; do
    grep -Fxq "$value" "provider-$id"
  done
done
echo 'ok 10 - counted and legacy streams preserve literal arguments'

source_parent=$(cat /proc/sys/kernel/random/uuid)
review_parent=$(cat /proc/sys/kernel/random/uuid)
for parent in "$source_parent" "$review_parent"; do
  RECURSIVE_SERVITOR_CLI_RUN_ID=$parent "$root/lib/record" create '' codex now 0 ''
done
export RECURSIVE_SERVITOR_CLI_RUN_ID=$source_parent
recursive-servitor job sh -c 'echo ran >> "$TEST_DIR/count"; echo shared-output; exit 7' |
  recursive-servitor schedule --provider codex --continue 2>source-receipt
owner=$(tail -n1 queue/order)
job_id=$(sed -n 's/^Job ID: //p' source-receipt)
[[ -n $job_id && $job_id != "$owner" ]]
export RECURSIVE_SERVITOR_CLI_RUN_ID=$review_parent
subscribe() {
  recursive-servitor schedule --after-job "$job_id" --provider codex --role role.md --prompt "$1" 2>sub-receipt
}
echo 'Subscriber role' > role.md
subscribe 'cancel this subscriber only'
discard=$(tail -n1 queue/order)
run_queued "$discard" > discarded-log 2>&1 &
discard_pid=$!
for ((i=0;i<100;i++)); do
  [[ $(sqlite3 -cmd '.timeout 5000' "$db" "SELECT state FROM runs WHERE id='$discard'") == job_wait ]] && break
  sleep .02
done
recursive-servitor stop --run-id "$discard"
wait "$discard_pid" || true
[[ ! -e provider-$discard && $(sqlite3 "$db" "SELECT state FROM runs WHERE id='$discard'") == stopped ]]
subscribe early
early=$(tail -n1 queue/order)
run_queued "$early" > early-log 2>&1 &
waiter=$!
for ((i=0;i<100;i++)); do
  [[ $(sqlite3 -cmd '.timeout 5000' "$db" "SELECT state FROM runs WHERE id='$early'") == job_wait ]] && break
  sleep .02
done
[[ ! -e provider-$early ]]
subscribe second
second=$(tail -n1 queue/order)
run_queued "$owner"
wait "$waiter"
run_queued "$second"
subscribe late
late=$(tail -n1 queue/order)
run_queued "$late"
for run in "$early" "$second" "$late"; do
  [[ $(sqlite3 "$db" "SELECT parent FROM runs WHERE id='$run'") = "$review_parent" ]]
  grep -Fxq 'Subscriber role' "provider-$run"
  grep -Fxq shared-output "provider-$run"
  grep -Fxq 'Exit status: 7' "provider-$run"
done
[[ $(cat count) == ran ]]
echo 'ok 11 - independent early and late subscribers receive the same failed result once per run'

job_id=$(sqlite3 "$db" "SELECT id FROM jobs WHERE run='$stoppable'")
subscribe cancelled
cancelled=$(tail -n1 queue/order)
if run_queued "$cancelled"; then exit 1; fi
[[ ! -e provider-$cancelled && $(sqlite3 "$db" "SELECT state FROM runs WHERE id='$cancelled'") == failed ]]
echo 'ok 12 - stopped source fails subscribers without starting a provider'

job_id=$(cat /proc/sys/kernel/random/uuid)
before=$(wc -l < queue/order)
if subscribe unknown; then exit 1; fi
[[ $(wc -l < queue/order) = "$before" ]]
grep -q unknown_job_id sub-receipt
echo 'ok 13 - unknown job rolls back subscriber registration before scheduling'
echo 'ok 14 - cancelling an independent subscriber leaves the producer and siblings runnable'

# The registered log is separate from the durable result. Inspect the active
# job from inside its command so no timing assumptions are needed.
cat > live-job <<'SH'
#!/bin/bash
set -euo pipefail
log="$TEST_DIR/live log"
ref=${RECURSIVE_SERVITOR_CLI_JOB_LIVE_LOG:?}
id=$RECURSIVE_SERVITOR_CLI_RUN_ID
inspect() { recursive-servitor monitor --run-id "$id" > "$TEST_DIR/live-view"; }
register() { printf '%s\0%s\0' "$(stat -c '%d:%i' "$1")" "$1" > "$ref"; }
echo normal-result
printf 'old-display-only\n' > "$log"
head -c 9000 /dev/zero | tr '\0' x >> "$log"
printf '\nfirst-display-only\n' >> "$log"
register "$log"
inspect
grep -Fq 'Live job output (last 8 KiB)' "$TEST_DIR/live-view"
grep -Fxq first-display-only "$TEST_DIR/live-view"
! grep -Fq old-display-only "$TEST_DIR/live-view" || exit 1
printf 'second-display-only\n' >> "$log"
inspect
grep -Fxq second-display-only "$TEST_DIR/live-view"
# Keep the old inode alive while replacing the path.
mv "$log" "$log.old"
echo wrong-identity > "$log"
inspect
! grep -Fq wrong-identity "$TEST_DIR/live-view" || exit 1
grep -Fxq normal-result "$TEST_DIR/live-view"
rm "$log"
ln -s "$log.old" "$log"
register "$log.old"
printf '%s\0%s\0' "$(stat -c '%d:%i' "$log.old")" "$log" > "$ref"
inspect
! grep -Fq first-display-only "$TEST_DIR/live-view" || exit 1
grep -Fxq normal-result "$TEST_DIR/live-view"
rm "$ref"
printf 'malformed' > "$ref"
inspect
grep -Fxq normal-result "$TEST_DIR/live-view"
rm -f "$ref" "$log" "$log.old"
echo end-result
SH
for mode in none build-test; do
  recursive-servitor job --resource "$mode" --command /bin/bash --arg "$tmp/live-job" |
    recursive-servitor schedule --provider codex --continue 2>live-receipt
  live_run=$(tail -n1 queue/order)
  live_job=$(sed -n 's/^Job ID: //p' live-receipt)
  run_queued "$live_run"
  grep -Fxq normal-result "provider-$live_run"
  grep -Fxq end-result "provider-$live_run"
  grep -Fxq 'Exit status: 0' "provider-$live_run"
  ! grep -Fq display-only "provider-$live_run" || exit 1
  ! grep -Fq display-only "$XDG_STATE_HOME/recursiveservitorcli/job-results/$live_job" || exit 1
done
echo 'ok 15 - active job display follows the existing bounded log and rejects stale identities, symlinks and malformed references'
echo 'ok 16 - classified and ordinary jobs retain only their normal result in continuation input and durable evidence'
