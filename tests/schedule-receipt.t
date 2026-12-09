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
echo diagnostic >&2
echo invocation >> "$FIXTURE/calls"
echo '{"outcome":"ok","refs":{"candidate":"C"}}'
SH
chmod +x at copilot
submit() {
  "$cli" schedule --launch-key "$key" --json --result-json --provider copilot --prompt "$1" --generation 0 --countdown 0
}
echo '1..6'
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
echo 'ok 4 - text adapter stdout supplies the durable result independently of stderr'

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
