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
echo '1..6'
n=0
for spec in 'codex-astra-high gpt-6.2-astra high' 'codex-sol-low gpt-6.2-sol low'; do
  read -r provider model effort <<< "$spec"
  printf '%s\n' exec --skip-git-repo-check --model "$model" --config "model_reasoning_effort=$effort" 'test prompt' > "$tmp/expected"
  "$root/providers/$provider" 'test prompt'
  cmp "$tmp/expected" "$ARGS_FILE"
  n=$((n+1))
  echo "ok $n - $provider explicit prompt and configuration"
  printf '%s\n' exec --skip-git-repo-check --model "$model" --config "model_reasoning_effort=$effort" - > "$tmp/expected"
  printf 'piped prompt\n' > "$tmp/input"
  "$root/providers/$provider" < "$tmp/input" > "$tmp/output"
  cmp "$tmp/expected" "$ARGS_FILE"
  cmp "$tmp/input" "$tmp/output"
  n=$((n+1))
  echo "ok $n - $provider stdin forwarding"
  rc=0
  MOCK_EXIT=75 "$root/providers/$provider" 'test prompt' || rc=$?
  [ "$rc" = 75 ]
  n=$((n+1))
  echo "ok $n - $provider preserves provider exit status"
done
