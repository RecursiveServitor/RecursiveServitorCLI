#!/bin/bash
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"
export PATH="$tmp:$PATH" XDG_STATE_HOME="$tmp/state"
unset RECURSIVE_SERVITOR_CLI_GENERATION RECURSIVE_SERVITOR_CLI_COUNTDOWN RECURSIVE_SERVITOR_CLI_CODEX_FALLBACK
printf '#!/bin/sh\nexec /bin/sh\n' > at
printf '#!/bin/sh\ncat >/dev/null\necho primary-error >&2\nexit 17\n' > codex
printf '#!/bin/sh\ncat > received\necho fallback-output\nexit "$TEST_FALLBACK_STATUS"\n' > copilot
printf '#!/bin/sh\ntouch "$XDG_STATE_HOME/../perl-called"\nexit 99\n' > perl
chmod +x at codex copilot perl
# Exercise scheduler fallback independently of the bundled Codex JSON parser.
mkdir -p engine/providers
cp "$root/schedule" engine/
cp -R "$root/lib" engine/
ln -s "$tmp/codex" engine/providers/codex
cp "$root/providers/copilot" engine/providers/
scheduler="$tmp/engine/schedule"
echo '1..5'
status=0
"$scheduler" codex task 1 1 2>log || status=$?
[[ $status = 17 ]]
grep -q primary-error "$XDG_STATE_HOME"/recursiveservitorcli/failures/run.*
echo 'ok 1 - unconfigured failure is saved'
export RECURSIVE_SERVITOR_CLI_CODEX_FALLBACK=copilot TEST_FALLBACK_STATUS=0
export RECURSIVE_SERVITOR_CLI_GENERATION=1 RECURSIVE_SERVITOR_CLI_COUNTDOWN=1
export RECURSIVE_SERVITOR_CLI_CALLER_PROMPT="$tmp/original"
echo original-task > original
"$root/job" --command sh --arg -c --arg 'echo ran >> count; echo job-result; exit 7' | "$scheduler" codex --continue >log
[[ $(wc -l < count) = 1 ]]
for expected in original-task job-result 'Exit status: 7' 'codex, exit status: 17' primary-error 'Generation: 2' 'Countdown: 0'; do
  grep -Fq "$expected" received
done
grep -q fallback-output log
echo 'ok 2 - fallback receives continuation without rerunning job'
export TEST_FALLBACK_STATUS=23 RECURSIVE_SERVITOR_CLI_COPILOT_FALLBACK=codex
status=0
"$scheduler" codex task 2>log || status=$?
[[ $status = 23 ]]
file=$(sed -n 's/^Provider failed. Recovery file: //p' log)
for expected in primary-error fallback-output 'copilot, exit status: 23'; do
  grep -Fq "$expected" "$file"
done
echo 'ok 3 - failed fallback saves both attempts'

[[ ! -e $tmp/perl-called ]]

printf '#!/bin/sh\necho "$1" >> delays\n' > sleep
chmod +x sleep
cat > codex <<'SH'
#!/bin/sh
cat > retry-input
if [ ! -f delays ]; then echo 'Error: ECONNRESET' >&2; exit 1; fi
grep -q ECONNRESET retry-input
SH
"$root/job" sh -c 'echo ran >> retry-job' | "$scheduler" codex --continue >log
[[ $(cat delays) = 5 && $(wc -l < retry-job) = 1 ]]
grep -q 'Check existing work' retry-input
echo 'ok 4 - network retry resumes with context and runs the job once'

rm delays
printf '#!/bin/sh\ncat >/dev/null\necho temporarily-unavailable\nexit 75\n' > codex
export TEST_FALLBACK_STATUS=0
"$scheduler" codex task >log
[[ $(cat delays) = $'5\n10' ]]
[[ $(grep -c 'Provider failure: codex, exit status: 75' received) = 3 ]]
grep -q fallback-output log
echo 'ok 5 - temporary failure backs off twice before fallback'
