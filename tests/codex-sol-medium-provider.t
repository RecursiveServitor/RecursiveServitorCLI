#!/bin/bash
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export PATH="$tmp:$PATH" ARGS_FILE="$tmp/args"
cat > "$tmp/codex" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" > "$ARGS_FILE"
if [ "$7" = "-" ]; then cat; fi
exit "${MOCK_EXIT:-0}"
EOF
chmod +x "$tmp/codex"
echo '1..3'
printf '%s\n' 'exec' '--skip-git-repo-check' '--model' 'gpt-6.2-sol' '--config' 'model_reasoning_effort=medium' 'test prompt' > "$tmp/expected"
"$root/providers/codex-sol-medium" 'test prompt'
cmp "$tmp/expected" "$ARGS_FILE"
echo 'ok 1 - explicit prompt preserves model and effort'
printf '%s\n' 'exec' '--skip-git-repo-check' '--model' 'gpt-6.2-sol' '--config' 'model_reasoning_effort=medium' '-' > "$tmp/expected"
printf 'piped prompt\n' > "$tmp/input"
"$root/providers/codex-sol-medium" < "$tmp/input" > "$tmp/output"
cmp "$tmp/expected" "$ARGS_FILE"
cmp "$tmp/input" "$tmp/output"
echo 'ok 2 - stdin prompt reaches Codex unchanged'
rc=0
MOCK_EXIT=75 "$root/providers/codex-sol-medium" 'test prompt' || rc=$?
[ "$rc" = 75 ]
echo 'ok 3 - provider exit status is preserved'
