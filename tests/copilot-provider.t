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

echo '1..7'
unset SERVITOR_COPILOT_ADD_DIR
"$root/providers/copilot" 'test prompt'
printf '%s\n' '-p' 'test prompt' > "$tmp/expected"
cmp "$tmp/expected" "$ARGS_FILE"
echo 'ok 1 - default prompt invocation is unchanged'

export SERVITOR_COPILOT_ADD_DIR="$tmp/project directory"
"$root/providers/copilot"
printf '%s\n' '--add-dir' "$SERVITOR_COPILOT_ADD_DIR" > "$tmp/expected"
cmp "$tmp/expected" "$ARGS_FILE"
echo 'ok 2 - piped invocation includes the allowed directory'

"$root/providers/copilot" 'test prompt'
printf '%s\n' '--add-dir' "$SERVITOR_COPILOT_ADD_DIR" '-p' 'test prompt' > "$tmp/expected"
cmp "$tmp/expected" "$ARGS_FILE"
echo 'ok 3 - prompt invocation includes the allowed directory'

mkdir -p "$tmp/engine/providers" "$tmp/engine/lib/copilot-sdk/node_modules/@microsoft/copilot-sdk"
cp "$root/providers/copilot" "$tmp/engine/providers/"
cp "$root"/lib/{structured-result,StructuredResult.pm,ExecutionResult.pm} "$tmp/engine/lib/"
cp "$root/lib/copilot-sdk/run.mjs" "$tmp/engine/lib/copilot-sdk/"
sdk="$tmp/engine/lib/copilot-sdk/node_modules/@microsoft/copilot-sdk"
printf '{"type":"module","exports":"./index.mjs"}\n' > "$sdk/package.json"
cat > "$sdk/index.mjs" <<'JS'
import assert from "node:assert/strict";
export const RuntimeConnection = { forSpawnedStdio: (runtime) => runtime };
export class CopilotClient {
  constructor(options) {
    assert.equal(options.runtime.workingDirectory, process.cwd());
    assert.equal(options.runtime.env.COPILOT_ALLOW_ALL, undefined);
    assert.equal(options.runtime.env.COPILOT_ASSISTED_APPROVAL, undefined);
    assert.match(options.runtime.path, /\/copilot$/);
  }
  async createSession(options) {
    assert.equal(options.model, "fixture-model");
    assert.equal(options.inference.reasoningEffort, "medium");
    assert.equal(options.permissions.mode, process.env.COPILOT_ASSISTED_APPROVAL ? "assisted" : "allow-all");
    assert.equal(options.permissions.onRequest().kind, "reject");
    assert.deepEqual(options.filesystem.additionalDirectories, [process.env.SERVITOR_COPILOT_ADD_DIR]);
    return {
      async sendAndWait({ prompt, responseSchema }) {
        assert.equal(prompt, "structured prompt\n");
        const [blocked, ok] = responseSchema.properties.result.anyOf;
        assert.deepEqual(blocked.properties.blocked.properties.refs.required, ["reason"]);
        assert.deepEqual(ok.properties.ok.properties.refs.required, ["candidate"]);
        const fields = process.env.INVALID_RESULT ? {} : { candidate: "candidate-A" };
        return { data: { content: JSON.stringify({ result: { ok: { refs: fields, extra_refs: [
          { key: "report", value: "Passed" },
        ] } } }) } };
      },
      async disconnect() {},
    };
  }
  async stop() {}
}
JS
export COPILOT_MODEL=fixture-model SERVITOR_COPILOT_REASONING_EFFORT=medium COPILOT_ALLOW_ALL=1
export SERVITOR_RESULT_CONTRACT="$tmp/contract" SERVITOR_RESULT_FILE="$tmp/result"
printf '{"ok":["candidate"],"blocked":["reason"]}\n' > "$SERVITOR_RESULT_CONTRACT"
printf 'structured prompt\n' | "$tmp/engine/providers/copilot" > "$tmp/output"
perl -MJSON::PP -ne 'my $r=decode_json($_); die unless $r->{outcome} eq "ok" && $r->{refs}{candidate} eq "candidate-A" && $r->{refs}{report} eq "Passed"' "$SERVITOR_RESULT_FILE"
cmp "$tmp/output" "$SERVITOR_RESULT_FILE"
echo 'ok 4 - structured Copilot passes the contract schema and publishes canonical refs'

printf 'structured prompt\n' | INVALID_RESULT=1 "$tmp/engine/providers/copilot" > "$tmp/output" 2> "$tmp/error"
test ! -s "$SERVITOR_RESULT_FILE"
grep -q 'Missing required ref candidate' "$tmp/error"
grep -q 'extra_refs' "$tmp/output"
echo 'ok 5 - an invalid completed answer is rejected and remains available for diagnostics'

printf 'structured prompt\n' | COPILOT_ASSISTED_APPROVAL=1 "$tmp/engine/providers/copilot" > "$tmp/output"
cmp "$tmp/output" "$SERVITOR_RESULT_FILE"
echo 'ok 6 - assisted approval is applied as an SDK session option'

rm -rf -- "$sdk"
if "$tmp/engine/providers/copilot" 'structured prompt' 2> "$tmp/error"; then exit 1; fi
grep -q 'npm ci --prefix' "$tmp/error"
echo 'ok 7 - a missing SDK reports the setup command before dispatch'
