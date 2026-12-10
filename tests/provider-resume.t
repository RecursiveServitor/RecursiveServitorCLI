#!/bin/bash
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cli=$root/bin/servitor
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"
export XDG_STATE_HOME="$tmp/state" FIXTURE="$tmp"
export PATH="$tmp:$PATH" ORIGINAL=c138e113-68dc-4da0-8dce-a1a2afa399e9
export FRESH=8580bc7b-30a6-42c5-a72d-3364713a560a
unset SERVITOR_GENERATION SERVITOR_COUNTDOWN
cat > at <<'SH'
#!/bin/sh
exec /bin/sh
SH
cat > codex <<'SH'
#!/bin/sh
set -eu
case " $* " in
  *" resume $ORIGINAL -"*)
    echo resume >> "$FIXTURE/calls"
    cat > "$FIXTURE/resume-input"
    case "$SCENARIO" in
      missing)
        printf 'Error: thread/resume: thread/resume failed: no rollout found for thread id %s (code -32600)\n' "$ORIGINAL" >&2
        exit 1
        ;;
      ambiguous) echo 'stream disconnected before completion' >&2; exit 75 ;;
    esac
    thread=$ORIGINAL
    ;;
  *)
    echo fresh >> "$FIXTURE/calls"
    cat > "$FIXTURE/fresh-input"
    if [ "$SCENARIO" = initial ]; then thread=$ORIGINAL; else thread=$FRESH; fi
    ;;
esac
printf '{"type":"thread.started","thread_id":"%s"}\n' "$thread"
printf '%s\n' '{"type":"item.completed","item":{"type":"agent_message","text":"done"}}'
SH
cat > copilot <<'SH'
#!/bin/sh
echo text >> "$FIXTURE/calls"
cat > "$FIXTURE/text-input"
echo 'text adapter done'
SH
chmod +x at codex copilot
printf 'Pinned task and review findings\n' > context
run_id() { sed -n 's/^servitor monitor //p' log; }
check_attempts() {
  local id=$1
  "$cli" run sessions "$id" | perl -MJSON::PP -ne '
    push @rows, decode_json($_);
    END {
      die "wrong modes" unless join(",",map { $_->{session_mode} } @rows) eq $ENV{EXPECT_MODES};
      die "wrong handles" unless join(",",map { $_->{session_handle} // "-" } @rows) eq $ENV{EXPECT_HANDLES};
      die "wrong source" if grep { ($_->{source_attempt_id} // "-") ne $ENV{EXPECT_SOURCE} } @rows;
    }'
}
echo '1..7'
SCENARIO=initial "$cli" schedule --provider codex --prompt original --generation 1 --countdown 0 > output 2>log
origin=$(run_id)
source=$("$cli" run sessions "$origin" | perl -MJSON::PP -ne 'print decode_json($_)->{attempt_id}')
continue_run() { "$cli" schedule --resume-attempt "$source" --prompt 'Take the next turn' --file context --generation 2 --countdown 0 "$@"; }

: > calls
SCENARIO=resume continue_run > output 2>log
resumed=$(run_id)
[ "$origin" != "$resumed" ]
[ "$(cat calls)" = resume ]
grep -qx 'Pinned task and review findings' resume-input
EXPECT_MODES=resumed EXPECT_HANDLES=$ORIGINAL EXPECT_SOURCE=$source check_attempts "$resumed"
echo 'ok 1 - Codex resumes the selected attempt with the full prompt and a new ServitorCLI run ID'

: > calls
continue_run --provider copilot > output 2>log
[ "$(cat calls)" = text ]
grep -qx 'Pinned task and review findings' text-input
EXPECT_MODES=fresh EXPECT_HANDLES=- EXPECT_SOURCE=$source check_attempts "$(run_id)"
echo 'ok 2 - another provider starts fresh with the same task and findings'

: > calls
SCENARIO=missing continue_run > output 2>log
[ "$(cat calls)" = $'resume\nfresh' ]
cmp resume-input fresh-input
EXPECT_MODES=unavailable,fresh EXPECT_HANDLES=-,$FRESH EXPECT_SOURCE=$source check_attempts "$(run_id)"
echo 'ok 3 - definitive missing-session response allows one fresh attempt'

: > calls
status=0
SCENARIO=ambiguous SERVITOR_CODEX_FALLBACK=copilot continue_run > output 2>log || status=$?
[ "$status" = 75 ]
[ "$(cat calls)" = resume ]
ambiguous=$(sqlite3 "$XDG_STATE_HOME/servitor/runs.sqlite3" \
  "SELECT run_id FROM run_continuations ORDER BY rowid DESC LIMIT 1")
EXPECT_MODES=resume_requested EXPECT_HANDLES=- EXPECT_SOURCE=$source check_attempts "$ambiguous"
echo 'ok 4 - ambiguous resume failure avoids retries and fallback dispatch'

if "$cli" schedule --resume-attempt 0966a285-d266-4f4f-a7f3-cd68a9c13123 \
  --prompt unknown --generation 1 --countdown 0 2>log; then
  exit 1
fi
grep -q 'known provider attempt' log
echo 'ok 5 - unknown attempt is rejected before scheduling'

mkdir -p .servitor/providers
printf '#!/bin/sh\nexec "$SERVITOR_BUILTIN_PROVIDERS/codex" "$@"\n' > .servitor/providers/reviewer
chmod +x .servitor/providers/reviewer
SCENARIO=initial "$cli" schedule --provider reviewer --prompt original --generation 1 --countdown 0 > output 2>log
source=$("$cli" run sessions "$(run_id)" | perl -MJSON::PP -ne 'print decode_json($_)->{attempt_id}')
: > calls
SCENARIO=resume continue_run > output 2>log
[ "$(cat calls)" = resume ]
EXPECT_MODES=resumed EXPECT_HANDLES=$ORIGINAL EXPECT_SOURCE=$source check_attempts "$(run_id)"
echo 'ok 6 - resume inherits and resolves a project provider by its semantic name'

mkdir -p another/.servitor/providers
cp .servitor/providers/reviewer another/.servitor/providers/reviewer
: > calls
(cd another; SCENARIO=resume "$cli" schedule --resume-attempt "$source" --prompt separate --generation 1 --countdown 0) > output 2>log
[ "$(cat calls)" = fresh ]
EXPECT_MODES=fresh EXPECT_HANDLES=$FRESH EXPECT_SOURCE=$source check_attempts "$(run_id)"
echo 'ok 7 - another project with the same provider name starts a fresh session'
