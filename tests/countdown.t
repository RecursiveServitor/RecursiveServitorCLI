#!/bin/bash
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"
export PATH="$tmp:$root/bin:$PATH" XDG_STATE_HOME="$tmp/state"
unset SERVITOR_RUN_ID SERVITOR_GENERATION SERVITOR_COUNTDOWN SERVITOR_CODEX_FALLBACK
printf '#!/bin/sh\nexec /bin/sh\n' > at
printf '#!/bin/sh\ncat\n' > codex
chmod +x at codex
echo '1..5'
export SERVITOR_GENERATION=5
export SERVITOR_CALLER_PROMPT="$tmp/prompt"
export SERVITOR_WORKER="$root/providers/codex"
printf 'parent task\n' > prompt
check() {
  local expected=$1
  shift
  servitor schedule "$@" > result
  grep -Fxq 'Generation: 6' result
  grep -Fxq "Countdown: $expected" result
}
reject() {
  if servitor schedule "$@" > result 2> error; then
    echo "Unexpected acceptance: $*" >&2
    exit 1
  fi
}
export SERVITOR_COUNTDOWN=unbounded
for n in 0 1 2 3 10 9223372036854775807 unbounded; do
  check "$n" --provider codex --prompt child --countdown "$n"
done
check unbounded --provider codex --prompt child
echo 'ok 1 - unbounded parents can create finite or unbounded children'
for parent in 1 2 3 4 5; do
  export SERVITOR_COUNTDOWN=$parent
  check "$((parent - 1))" --provider codex --prompt child
  for ((n=0; n<parent; n++)); do
    check "$n" --provider codex --prompt child --countdown "$n"
  done
  for n in "$parent" "$((parent+1))" unbounded; do
    reject --provider codex --prompt child --countdown "$n"
    grep -Fq 'strictly less' error
  done
done
echo 'ok 2 - finite parent permits exactly smaller nonnegative countdowns'
export SERVITOR_COUNTDOWN=0
for n in 0 1 unbounded; do
  reject --provider codex --prompt child --countdown "$n"
  grep -Fq 'Countdown reached zero' error
done
reject --provider codex --prompt child
echo 'ok 3 - leaves cannot delegate'
export SERVITOR_COUNTDOWN=unbounded
for n in -1 01 1.5 foo '' 9223372036854775808; do
  reject --provider codex --prompt child --countdown "$n"
  grep -Fq 'Expected a nonnegative countdown' error
done
reject --provider codex --prompt child --generation 1
grep -Fq 'Child generation is inherited' error
echo 'ok 4 - invalid counts and explicit child generation rejected'
export SERVITOR_COUNTDOWN=3
check 0 --reuse --countdown 0
grep -Fxq 'parent task' result
reject --reuse --countdown 3
servitor job --command printf --arg job-result | servitor schedule --provider codex --continue --countdown 1 > result
grep -Fxq 'Countdown: 1' result
grep -Fxq 'job-result' result
if servitor job --command true | servitor schedule --provider codex --continue --countdown 3 > result 2> error; then exit 1; fi
grep -Fq 'strictly less' error
echo 'ok 5 - reuse and job continuations obey the same countdown boundary'
