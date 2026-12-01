#!/bin/bash
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"
export PATH="$tmp:$PATH" XDG_STATE_HOME="$tmp/state"
unset RECURSIVE_SERVITOR_CLI_RUN_ID RECURSIVE_SERVITOR_CLI_GENERATION RECURSIVE_SERVITOR_CLI_COUNTDOWN
cat > at <<'SH'
#!/bin/bash
export -p > queued-env
cat > queued-script
echo 'job 42 at tomorrow' >&2
SH
printf '#!/bin/sh\ncat > delivered\n' > codex
chmod +x at codex
echo '1..2'
i=0
for revision in a539e4b 4affe22; do
  git -C "$root" archive "$revision" | tar -x
  ./schedule codex "queued by $revision" 1 0
  cp "$root/lib/record" lib/record
  (source queued-env && exec /bin/sh queued-script)
  grep -q "queued by $revision" delivered
  i=$((i + 1))
  count=$(sqlite3 "$XDG_STATE_HOME/recursiveservitorcli/runs.sqlite3" "select count(*) from runs where state='finished'")
  [[ $count = "$i" ]]
  echo "ok $i - submission from $revision finishes after recorder upgrade"
done
