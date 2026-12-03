#!/bin/bash
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"
cp -r "$root"/{bin,providers,lib,schedule} .
export PATH="$tmp:$PATH" XDG_STATE_HOME="$tmp/state"
unset RECURSIVE_SERVITOR_CLI_GENERATION RECURSIVE_SERVITOR_CLI_COUNTDOWN
printf '#!/bin/sh\nexec /bin/sh\n' > at
printf '#!/bin/sh\ncat\n' > providers/my-agent
printf '#!/bin/sh\nexit 3\n' > providers/other
touch providers/disabled
chmod +x at providers/my-agent providers/other
echo '1..6'
./schedule my-agent task 1 1 > result
grep -q 'schedule --provider my-agent' result
grep 'Available providers:' result | grep -qw other
if grep -qw disabled result; then exit 1; fi
echo 'ok 1 - executable adapters run and appear in prompts'
RECURSIVE_SERVITOR_CLI_OTHER_FALLBACK=my-agent ./schedule other task 1 0 > result
grep -q 'other, exit status: 3' result
echo 'ok 2 - custom primary hands off to custom fallback'
for invalid in ../schedule disabled missing; do
  if ./schedule "$invalid" task 1 0 2>/dev/null; then exit 1; fi
  if RECURSIVE_SERVITOR_CLI_MY__AGENT_FALLBACK="$invalid" ./schedule my-agent task 1 0 2>/dev/null; then exit 1; fi
done
echo 'ok 3 - invalid primary and fallback rejected'

cat > providers/my-agent <<'SH'
#!/bin/sh
set -eu
cat > "input-$RECURSIVE_SERVITOR_CLI_GENERATION"
if [ "$RECURSIVE_SERVITOR_CLI_COUNTDOWN" = 1 ]; then
  echo updated > original
  ./bin/recursive-servitor schedule --reuse
  cp input-1 inherited
  ./bin/recursive-servitor schedule --reuse --file 'new notes' --prompt 'Check the rollback next' --file final
fi
SH
echo first > original
echo second > 'new notes'
echo third > final
./schedule --file original --countdown 1 --provider my-agent --generation 0 --prompt 'parent task'
sed '/^\[RecursiveServitorCLI\]/,$d' input-1 | sed '/^$/d' > body
printf '%s\n' 'parent task' "[File: $tmp/original]" updated 'Check the rollback next' "[File: $tmp/new notes]" second "[File: $tmp/final]" third > expected
cmp expected body
sed '/^\[RecursiveServitorCLI\]/,$d' inherited | sed '/^$/d' > body
printf '%s\n' 'parent task' "[File: $tmp/original]" updated > expected
cmp expected body
[[ $(grep -Fxc '[RecursiveServitorCLI]' input-1) = 1 ]]
grep -Fxq 'Countdown: 0' input-1
grep -Fq 'schedule --reuse' input-0
echo 'ok 4 - reuse reloads inherited files and appends new inputs in order'

./bin/recursive-servitor schedule --help > help
for flag in provider prompt generation countdown name role file at reuse continue; do
  grep -Eq "^  --${flag}([[:space:]]|$)" help
done
grep -q '^  -h, --help ' help
echo 'ok 5 - schedule help describes each named option'

printf 'role instructions\n' > 'Orc role.md'
./schedule --role 'Orc role.md' --name Orc --provider my-agent --generation 0 --countdown 1
grep -Fxq 'Name: Orc #1' input-0
grep -Fxq 'Name: Orc #2' input-1
grep -Fxq 'Role: Orc role.md' input-0
grep -Fxq 'Role: Orc role.md' input-1
echo 'ok 6 - root and reused prompts show the recorded name, counter, and role'
