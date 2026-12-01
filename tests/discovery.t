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
echo '1..3'
./schedule my-agent task 1 1 > result
grep -q 'schedule my-agent' result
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
