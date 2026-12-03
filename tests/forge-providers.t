#!/bin/sh
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export PATH="$tmp:$PATH" ARGS_FILE="$tmp/args"

cat > "$tmp/codex" <<'EOF'
#!/bin/sh
set -eu
printf '%s\000' "$@" > "$ARGS_FILE"
cat
exit "${MOCK_EXIT:-0}"
EOF
chmod +x "$tmp/codex"
printf 'First line of the prompt\nSecond line without a trailing newline' > "$tmp/input"

echo '1..9'
n=0
check_provider() {
  provider=$1
  model=$2
  effort=$3
  adapter="$root/providers/$provider"

  printf '%s\000' --sandbox danger-full-access --ask-for-approval never exec \
    --skip-git-repo-check --model "$model" --config "model_reasoning_effort=$effort" - \
    > "$tmp/expected"
  MOCK_EXIT=0 "$adapter" < "$tmp/input" > "$tmp/output"
  cmp "$tmp/expected" "$ARGS_FILE"
  n=$((n+1))
  echo "ok $n - $provider argument order and configuration"

  cmp "$tmp/input" "$tmp/output"
  n=$((n+1))
  echo "ok $n - $provider stdin forwarding"

  rc=0
  MOCK_EXIT=75 "$adapter" < "$tmp/input" > /dev/null || rc=$?
  [ "$rc" = 75 ]
  n=$((n+1))
  echo "ok $n - $provider preserves Codex exit status"
}

check_provider codex-astra-high-forge gpt-6.2-astra high
check_provider codex-sol-medium-forge gpt-6.2-sol medium
check_provider codex-sol-low-forge gpt-6.2-sol low
