#!/bin/bash
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"
export XDG_STATE_HOME="$tmp/state" PATH="$tmp:$root/bin:$PATH"
rec=$root/lib/record
unset SERVITOR_GENERATION SERVITOR_COUNTDOWN
echo '1..6'
printf '#!/bin/sh\ncat > queued\necho "job 42 at tomorrow" >&2\n' > at
chmod +x at
servitor schedule codex task 0 1 2>receipt
id=$(awk '/^servitor monitor/{print $3}' receipt)
printf '#!/bin/sh\necho "SERVITOR_RUN_ID=%s; export SERVITOR_RUN_ID"\n' "$id" > at
printf '#!/bin/sh\necho "$1" > removed\n' > atrm
chmod +x atrm
servitor stop "$id"
[[ $(cat removed) = 42 ]]
export SERVITOR_RUN_ID=$id SERVITOR_RECORDER=$rec SERVITOR_WORKER=/bin/true SERVITOR_FALLBACK=
if sh queued; then exit 1; fi
if SERVITOR_RUN_ID=abcd "$rec" create "$id" codex now 1 ''; then exit 1; fi
echo 'ok 1 - stopped queue entry removed, late start and child rejected'

export SERVITOR_RUN_ID=aaaa
"$rec" create '' codex now 0 ''
SERVITOR_RUN_ID=bbbb "$rec" create aaaa codex now 1 ''
SERVITOR_RUN_ID=cccc "$rec" create aaaa codex now 1 ''
sh -c 'sleep 60 & echo $! > child; wait' &
runner=$!
trap 'kill "$runner" 2>/dev/null || true; rm -rf -- "$tmp"' EXIT
for i in {1..100}; do [[ -s child ]] && break; sleep .01; done
SERVITOR_RUN_ID=bbbb "$rec" provider codex '' 0 "$runner"
servitor stop --run-id bbbb
wait "$runner" && exit 1
[[ ! -e /proc/$(cat child)/stat ]] || grep -q ') Z ' "/proc/$(cat child)/stat"
SERVITOR_RUN_ID=dddd "$rec" create cccc codex now 2 ''
servitor monitor bbbb | grep -q stopped
echo 'ok 2 - stop terminates the runner and child while its sibling can delegate'

unset SERVITOR_RUN_ID
db=$XDG_STATE_HOME/servitor/runs.sqlite3
cat > at <<'SH'
#!/bin/sh
if [ "$1" = -c ]; then
  printf 'SERVITOR_RUN_ID=%s; export SERVITOR_RUN_ID\n' "$(cat submitting)"
  exit
fi
cat >/dev/null
echo "$SERVITOR_RUN_ID" > submitting
servitor stop "$SERVITOR_RUN_ID" >&2
servitor monitor > pending
echo 'job 93 at tomorrow' >&2
SH
servitor schedule codex task 0 1 2>receipt
grep -q 'stopping.*awaiting submission receipt' pending
[[ $(cat removed) = 93 ]]
id=$(cat submitting)
[[ $(sqlite3 "$db" "SELECT state || at_id FROM runs WHERE id='$id'") = stopped93 ]]
echo 'ok 3 - stop during submission removes the late queue entry'

export SERVITOR_RUN_ID=eeee
"$rec" create '' codex now 0 ''
"$rec" queued 94 tomorrow
echo eeee > submitting
printf '#!/bin/sh\nkill -TERM "$PPID"\n' > atrm
if servitor stop eeee; then exit 1; fi
servitor monitor > pending
grep -q 'eeee.*stopping' pending
printf '#!/bin/sh\necho "$1" > removed\n' > atrm
servitor stop eeee
[[ $(cat removed) = 94 ]]
[[ $(sqlite3 "$db" "SELECT state FROM runs WHERE id='eeee'") = stopped ]]
echo 'ok 4 - interrupted cleanup stays visible until a successful retry'

unset SERVITOR_RUN_ID SERVITOR_CODEX_FALLBACK
printf '#!/bin/sh\nexec sh\n' > at
printf '#!/bin/sh\ncat >/dev/null\necho attempt >> attempts\nexit 75\n' > codex
printf '#!/bin/sh\necho "$SERVITOR_RUN_ID" > backing-off\nexec /bin/sleep 10\n' > sleep
chmod +x codex sleep
servitor schedule codex task 0 0 >backoff-log 2>&1 &
submission=$!
for i in {1..300}; do [[ -s backing-off ]] && break; /bin/sleep .01; done
id=$(cat backing-off)
workdir=$(sqlite3 "$db" "SELECT workdir FROM run_resources WHERE run='$id'")
[[ -f $workdir/input ]]
servitor stop --run-id "$id"
wait "$submission" && exit 1
[[ ! -e $workdir ]]
[[ $(cat attempts) = attempt ]]
[[ $(sqlite3 "$db" "SELECT state FROM runs WHERE id='$id'") = stopped ]]
echo 'ok 5 - stop terminates a runner during retry backoff'

# A parent runner is stopped while its scheduler is waiting inside at.
unset SERVITOR_RUN_ID
export SERVITOR_RUN_ID=abcd
"$rec" create '' codex now 0 ''
cat > at <<'SH'
#!/bin/sh
if [ "$1" = -c ]; then
  printf 'SERVITOR_RUN_ID=%s; export SERVITOR_RUN_ID\n' "$(cat child-id)"
  exit
fi
echo "$SERVITOR_RUN_ID" > child-id
exec /bin/sleep 15
SH
printf '#!/bin/sh\necho "95 tomorrow"\n' > atq
chmod +x atq
sh -c 'servitor schedule codex task 0 0; exit $?' &
runner=$!
"$rec" provider codex '' 0 "$runner"
for i in {1..300}; do [[ -s child-id ]] && break; /bin/sleep .01; done
child_id=$(cat child-id)
servitor stop abcd
wait "$runner" && exit 1
[[ $(cat removed) = 95 ]]
[[ $(sqlite3 "$db" "SELECT state FROM runs WHERE id='$child_id'") = stopped ]]
echo 'ok 6 - stop reconciles a queued child after terminating its submitter'
