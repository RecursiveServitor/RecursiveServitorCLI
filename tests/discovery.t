#!/bin/bash
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"
cp -r "$root"/{bin,providers,lib,schedule} .
export PATH="$tmp:$PATH" XDG_STATE_HOME="$tmp/state"
unset SERVITOR_GENERATION SERVITOR_COUNTDOWN
printf '#!/bin/sh\nexec /bin/sh\n' > at
printf '#!/bin/sh\ncat\n' > providers/my-agent
printf '#!/bin/sh\nexit 3\n' > providers/other
touch providers/disabled
chmod +x at providers/my-agent providers/other
echo '1..11'
./schedule my-agent task 1 1 > result
grep -q 'schedule --provider my-agent' result
grep 'Available providers:' result | grep -qw other
if grep -qw disabled result; then exit 1; fi
echo 'ok 1 - executable adapters run and appear in prompts'
SERVITOR_OTHER_FALLBACK=my-agent ./schedule other task 1 0 > result
grep -q 'other, exit status: 3' result
echo 'ok 2 - custom primary hands off to custom fallback'
for invalid in ../schedule disabled missing; do
  if ./schedule "$invalid" task 1 0 2>/dev/null; then exit 1; fi
  if SERVITOR_MY__AGENT_FALLBACK="$invalid" ./schedule my-agent task 1 0 2>/dev/null; then exit 1; fi
done
echo 'ok 3 - invalid primary and fallback rejected'

cat > providers/my-agent <<'SH'
#!/bin/sh
set -eu
cat > "input-$SERVITOR_GENERATION"
if [ "$SERVITOR_COUNTDOWN" = 1 ]; then
  echo updated > original
  ./bin/servitor schedule --reuse
  cp input-1 inherited
  ./bin/servitor schedule --reuse --file 'new notes' --prompt 'Check the rollback next' --file final
fi
SH
echo first > original
echo second > 'new notes'
echo third > final
./schedule --file original --countdown 1 --provider my-agent --generation 0 --prompt 'parent task'
sed '/^\[ServitorCLI\]/,$d' input-1 | sed '/^$/d' > body
printf '%s\n' 'parent task' 'Check the rollback next' "[File: $tmp/new notes]" second "[File: $tmp/final]" third > expected
cmp expected body
sed '/^\[ServitorCLI\]/,$d' inherited | sed '/^$/d' > body
printf '%s\n' 'parent task' "[File: $tmp/original]" updated > expected
cmp expected body
[[ $(grep -Fxc '[ServitorCLI]' input-1) = 1 ]]
grep -Fxq 'Countdown: 0' input-1
grep -Fq 'schedule --reuse' input-0
echo 'ok 4 - reuse reloads inherited files or replaces the list in order'

./bin/servitor schedule --help > help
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

"$root/bin/servitor" run --help | grep -q 'run \[--policy PATH\]'
"$root/bin/servitor" telos interview --help | grep -q 'start --brief-file'
echo 'ok 7 - the installed executable exposes controller and component commands'

"$root/bin/servitor" workspace list > workspaces
test ! -s workspaces
"$root/bin/servitor" run --help > controller-help
grep -Fq 'run {show|sessions} RUN_ID' controller-help
echo 'ok 8 - workspace list and controller run route from the top level'

mkdir -p 'project one/.servitor/providers' 'project one/src' 'project two/.servitor/providers'
git -C 'project one' init -q
git -C 'project two' init -q
for project in 'project one' 'project two'; do
  printf '#!/bin/sh\necho "%s"\ncat\n' "$project" > "$project/.servitor/providers/reviewer"
  chmod +x "$project/.servitor/providers/reviewer"
done
printf '#!/bin/sh\nexec "$SERVITOR_BUILTIN_PROVIDERS/my-agent" "$@"\n' > 'project one/.servitor/providers/alias'
printf '#!/bin/sh\necho project-override\ncat\n' > 'project one/.servitor/providers/my-agent'
chmod +x 'project one/.servitor/providers/'{alias,my-agent}
(
  cd 'project one/src'
  "$tmp/schedule" reviewer task 1 1 > "$tmp/project-result"
  grep -Fxq 'project one' "$tmp/project-result"
  grep -Eq '^.*Available providers:.*\breviewer\b' "$tmp/project-result"
  "$tmp/schedule" my-agent task 1 0 | grep -Fxq project-override
)
(cd 'project two'; "$tmp/schedule" reviewer task 1 0) | grep -Fxq 'project two'
if ./schedule reviewer task 1 0 2>/dev/null; then exit 1; fi
echo 'ok 9 - project names are scoped by checkout and shadow bundled names'

(
  cd 'project one'
  SERVITOR_OTHER_FALLBACK=reviewer "$tmp/schedule" other task 1 0 > "$tmp/project-result"
  grep -Fxq 'project one' "$tmp/project-result"
  "$tmp/schedule" alias task 1 0
  test -s input-1
)
echo 'ok 10 - bundled adapters can fall back to project adapters and project aliases can call bundled adapters'

printf '#!/bin/sh\nexit 3\n' > 'project one/.servitor/providers/reviewer'
(
  cd 'project one'
  SERVITOR_REVIEWER_FALLBACK=my-agent "$tmp/schedule" reviewer task 1 0 > "$tmp/project-result"
  grep -Fxq project-override "$tmp/project-result"
  SERVITOR_REVIEWER_FALLBACK=alias "$tmp/schedule" reviewer task 1 0
  test -s input-1
)
echo 'ok 11 - project fallback resolves through the same provider list'
