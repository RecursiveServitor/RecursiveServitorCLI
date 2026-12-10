#!/bin/bash
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cli=$root/bin/servitor
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"
export XDG_STATE_HOME="$tmp/state" PATH="$tmp:$PATH" FIXTURE="$tmp"
key=c7a7c0d8-e69b-4b42-9fea-3ea8c3a526a5
cat > at <<'SH'
#!/bin/sh
set -eu
if [ ! -f "$FIXTURE/accepted" ]; then
  cat > "$FIXTURE/accepted"
  kill -KILL "$PPID"
  exit
fi
cat > "$FIXTURE/replay"
sh "$FIXTURE/accepted"
if sh "$FIXTURE/replay"; then exit 1; fi
echo 'job 1 at now' >&2
SH
cat > copilot <<'SH'
#!/bin/sh
cat >/dev/null
test "$1" = --output-format && test "$2" = json || exit 2
echo diagnostic >&2
echo invocation >> "$FIXTURE/calls"
printf '%s\n' '{"type":"assistant.message","data":{"content":"{\"outcome\":\"ok\",\"refs\":{\"candidate\":\"C\"}}"}}'
printf '%s\n' '{"type":"result","exitCode":0}'
SH
chmod +x at copilot
submit() {
  "$cli" schedule --launch-key "$key" --json --result-json --provider copilot --prompt "$1" --generation 0 --countdown 0
}
echo '1..8'
if submit task > receipt 2>log; then exit 1; fi
submit task > receipt 2>log
[ "$(cat receipt)" = "{\"run_id\":\"$key\"}" ]
[ "$(wc -l < calls)" -eq 1 ]
echo 'ok 1 - lost submission receipt replays and fences duplicate provider entry'
submit task > replay
cmp receipt replay
[ "$(wc -l < calls)" -eq 1 ]
echo 'ok 2 - finished replay returns the same JSON receipt'
if submit different >receipt 2>log; then exit 1; fi
grep -q 'different inputs' log
echo 'ok 3 - conflicting launch-key reuse fails'
"$cli" run show "$key" | perl -MJSON::PP -ne 'my $r=decode_json($_); die unless $r->{state} eq "finished" && $r->{attempt_id} && $r->{provider} eq "copilot" && $r->{result}{refs}{candidate} eq "C"'
echo 'ok 4 - the adapter takes the durable result from the assistant JSONL event'

if "$cli" schedule --launch-key "$key" --json --result-json --result-contract '{"ok":["candidate"]}' \
  --provider copilot --prompt task --generation 0 --countdown 0 >receipt 2>log; then exit 1; fi
grep -q 'different inputs' log
echo 'ok 5 - changing the result contract changes the launch identity inputs'

mkdir without-at
for tool in realpath mktemp base64 mkdir flock cat sha256sum rm; do
  ln -s "$(command -v "$tool")" "without-at/$tool"
done
key=41da50bb-8752-4c75-a247-2d46e0c3fbfd
status=0
PATH="$tmp/without-at" XDG_STATE_HOME="$tmp/no-at-state" submit task >receipt 2>log || status=$?
[ "$status" -eq 69 ]
[ ! -s receipt ]
[ ! -e "$tmp/no-at-state/servitor/runs.sqlite3" ]
grep -q 'install the at package and start atd' log
echo 'ok 6 - missing at leaves the launch key available for retry'

cat > at <<'SH'
#!/bin/sh
/bin/sh || :
echo 'job 2 at now' >&2
SH
cat > copilot <<'SH'
#!/bin/sh
set -eu
cat >/dev/null
test "$1" = --output-format && test "$2" = json
printf '%s\n' '{"type":"session.start","data":{}}'
case "$SERVITOR_RUN_ID" in
  57fba8b1-685a-4388-aa66-97c001ee4815)
    printf '%s\n' '{"type":"assistant.message","data":{"content":"Starting work","toolRequests":[{"name":"read"}]}}'
    printf '%s\n' '{"type":"assistant.message","data":{"content":"```json\n{\"outcome\":\"ok\",\"refs\":{\"candidate\":\"C\"}}\n```"}}'
    ;;
  *)
    printf '%s\n' '{"type":"assistant.message","data":{"content":"{\"outcome\":\"ok\",\"refs\":{\"candidate\":\"old\"}}"}}'
    printf '%s\n' '{"type":"assistant.message","data":{"content":"Rejected payload body","toolRequests":[{"name":"read"}]}}'
    echo 'Provider diagnostic' >&2
    ;;
esac
printf '%s\n' '{"type":"result","exitCode":0}'
SH
key=57fba8b1-685a-4388-aa66-97c001ee4815
submit task >receipt 2>log
"$cli" run show "$key" | perl -MJSON::PP -ne 'my $r=decode_json($_); die unless $r->{state} eq "finished" && $r->{result}{refs}{candidate} eq "C"'
echo 'ok 7 - Copilot extracts the final answer and unwraps its JSON fence'

key=bc1e5522-d0b1-4ad3-8717-ee818dc50e4d
submit task >receipt 2>log
recovery=$("$cli" run show "$key" | perl -MJSON::PP -ne 'my $r=decode_json($_); die unless $r->{state} eq "failed"; print $r->{detail}')
grep -q 'Rejected payload body' "$recovery"
grep -q 'Provider diagnostic' "$recovery"
echo 'ok 8 - rejected result bytes and diagnostics survive cleanup'
