#!/bin/bash
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cli=$root/bin/servitor
tmp=$(mktemp -d)
trap 'touch "$tmp/release"; rm -rf -- "$tmp"' EXIT
cd "$tmp"
export XDG_STATE_HOME="$tmp/state" FIXTURE="$tmp"
export PATH="$tmp:$PATH" SERVITOR_CODEX_FALLBACK=codex-sol-low
unset SERVITOR_GENERATION SERVITOR_COUNTDOWN
cat > at <<'SH'
#!/bin/sh
exec /bin/sh
SH
cat > sleep <<'SH'
#!/bin/sh
case "$1" in 5|10) exit 0 ;; esac
exec /bin/sleep "$@"
SH
cat > codex <<'SH'
#!/bin/sh
set -eu
case " $* " in *" --json "*) ;; *) exit 99 ;; esac
cat > "$FIXTURE/codex-input"
if [ "$SERVITOR_WORKER" != "${SERVITOR_WORKER%/codex}" ]; then
  if [ ! -f "$FIXTURE/run-id" ]; then
    printf '%s\n' "$SERVITOR_RUN_ID" > "$FIXTURE/run-id"
    printf '%s\n' '{"type":"thread.started","thread_id":"first-session"}'
    printf '%s\n' '{"type":"thread.started","thread_id":"first-session"}'
    printf '%s\n' '{"type":"thread.started","thread_id":"conflicting-session"}'
    printf '%s\n' '{"type":"item.started","item":{"type":"command_execution","command":"private command"}}'
    printf '%s\n' '{"type":"item.completed","item":{"type":"reasoning","text":"private reasoning"}}'
    printf 'malformed output\n' >&1
    printf 'provider diagnostic\n' >&2
    for i in $(seq 1 500); do
      [ ! -f "$FIXTURE/release" ] || exit 75
      /bin/sleep 0.02
    done
    exit 97
  fi
  printf '%s\n' '{"type":"thread.started","thread_id":"retry-session"}'
  exit 42
fi
printf '%s\n' '{"type":"thread.started"}'
printf '%s\n' '{"type":"item.completed","item":{"type":"agent_message","text":"fallback answer"}}'
exit 0
SH
chmod +x at codex sleep
echo '1..7'
"$cli" schedule --provider codex --prompt example --generation 1 --countdown 0 > "$tmp/output" 2> "$tmp/log" &
pid=$!
for i in $(seq 1 500); do
  if [ -s "$tmp/run-id" ]; then
    run=$(cat "$tmp/run-id")
    if "$cli" run sessions "$run" > "$tmp/live" && grep -q 'first-session' "$tmp/live"; then
      break
    fi
  fi
  /bin/sleep 0.02
done
grep -q '"ended_at":null' "$tmp/live"
kill -0 "$pid"
echo 'ok 1 - handle is queryable before provider exit'
"$cli" monitor "$run" > "$tmp/monitor"
grep -Eq 'session_handle  codex attempt .* first-session' "$tmp/monitor"
[ "$(grep -c 'session_handle  ' "$tmp/monitor")" = 1 ]
echo 'ok 2 - monitor shows one durable event despite duplicate and conflicting reports'
printf 'Spec and instructions\n' > body
spec=$("$cli" telos spec publish --title Progress --body-file body | perl -MJSON::PP -ne 'print decode_json($_)->{id}')
work=$("$cli" telos work create --spec-id "$spec" --spec-revision 1 --instructions-file body --criteria-file body |
  perl -MJSON::PP -ne 'print decode_json($_)->{ref}')
"$cli" telos execution create --id progress --ref "$work" >/dev/null
"$cli" telos execution update --id progress --run-id "$run" >/dev/null
"$cli" run progress "$run" > progress.json
perl -MJSON::PP -ne '
  my $page = decode_json($_);
  die unless !defined($page->{attempt}{ended_at}) && @{$page->{events}} == 1
      && $page->{events}[0]{text} eq "Running a command" && $page->{cursor} > 0;
' progress.json
attempt=$(perl -MJSON::PP -ne 'print decode_json($_)->{attempt}{attempt_id}' progress.json)
cursor=$(perl -MJSON::PP -ne 'print decode_json($_)->{cursor}' progress.json)
"$cli" run progress "$run" "$attempt" "$cursor" |
  perl -MJSON::PP -ne 'die if @{decode_json($_)->{events}}'
mkdir other
status=0
(cd other && "$cli" run progress "$run" "$attempt") >/dev/null 2>&1 || status=$?
[ "$status" = 44 ]
echo 'ok 3 - live progress is cursor-based, curated, and scoped to the linked project'
touch "$tmp/release"
wait "$pid"
"$cli" run sessions "$run" > "$tmp/sessions"
perl -MJSON::PP -ne '
  push @rows, decode_json($_);
  END {
    die "expected three attempts" unless @rows == 3;
    die "incorrect attempt order or handle"
      unless join(q{,},map { $_->{session_handle} // q{-} } @rows) eq q{first-session,retry-session,-};
    die "incorrect provider order" unless join(q{,},map { $_->{provider} } @rows) eq q{codex,codex,codex-sol-low};
    die "incorrect exit statuses" unless join(q{,},map { $_->{exit_status} } @rows) eq q{75,42,0};
    die "missing exit time" if grep { !defined $_->{ended_at} } @rows;
    my %ids = map { $_->{attempt_id} => 1 } @rows;
    die "reused attempt ID" unless keys(%ids) == 3;
  }' "$tmp/sessions"
echo 'ok 4 - retries and fallback retain separate attempt records and exit statuses'
grep -qx 'fallback answer' "$tmp/output"
grep -qx 'provider diagnostic' "$tmp/codex-input"
grep -qx 'malformed output' "$tmp/codex-input"
echo 'ok 5 - scheduled Codex still emits final answer text'
"$cli" run progress "$run" "$attempt" |
  perl -MJSON::PP -ne '
    my $page = decode_json($_);
    die unless @{$page->{attempts}} == 3 && $page->{attempt}{exit_status} == 75
        && $page->{events}[0]{text} eq "Running a command";
  '
echo 'ok 6 - previous progress survives fallback and scheduler cleanup'
printf '#!/bin/sh\nprintf "plain output\\n"\n' > "$tmp/text-fixture"
chmod +x "$tmp/text-fixture"
# A built-in text provider is exercised separately, with the same scheduler.
printf '#!/bin/sh\nexec "$FIXTURE/text-fixture"\n' > "$tmp/copilot"
chmod +x "$tmp/copilot"
"$cli" schedule --provider copilot --prompt example --generation 1 --countdown 0 > "$tmp/text-output" 2> "$tmp/text-log"
text_run=$(sed -n 's/^servitor monitor //p' "$tmp/text-log")
"$cli" run sessions "$text_run" | grep -q '"session_handle":null'
grep -qx 'plain output' "$tmp/text-output"
echo 'ok 7 - existing text adapter records an attempt with no session handle'
