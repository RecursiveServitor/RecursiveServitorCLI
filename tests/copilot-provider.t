#!/bin/bash
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export PATH="$tmp:$PATH" ARGS_FILE="$tmp/args"
cat > "$tmp/copilot" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" > "$ARGS_FILE"
EOF
chmod +x "$tmp/copilot"

echo '1..3'
unset RECURSIVE_SERVITOR_CLI_COPILOT_ADD_DIR
"$root/providers/copilot" 'test prompt'
printf '%s\n' '-p' 'test prompt' > "$tmp/expected"
cmp "$tmp/expected" "$ARGS_FILE"
echo 'ok 1 - default prompt invocation is unchanged'

export RECURSIVE_SERVITOR_CLI_COPILOT_ADD_DIR="$tmp/project directory"
"$root/providers/copilot"
printf '%s\n' '--add-dir' "$RECURSIVE_SERVITOR_CLI_COPILOT_ADD_DIR" > "$tmp/expected"
cmp "$tmp/expected" "$ARGS_FILE"
echo 'ok 2 - piped invocation includes the allowed directory'

"$root/providers/copilot" 'test prompt'
printf '%s\n' '--add-dir' "$RECURSIVE_SERVITOR_CLI_COPILOT_ADD_DIR" '-p' 'test prompt' > "$tmp/expected"
cmp "$tmp/expected" "$ARGS_FILE"
echo 'ok 3 - prompt invocation includes the allowed directory'
