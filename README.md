# RecursiveServitorCLI

Schedule a Codex or Copilot CLI executor to run at a chosen time in the current directory. On Linux, install `at`, start `atd`, and make sure your chosen CLI is on PATH and signed in.

## Setup

```sh
git clone https://github.com/Serdan/RecursiveServitorCLI.git "$HOME/RecursiveServitorCLI"
export PATH="$HOME/RecursiveServitorCLI:$PATH"
```

Add the export line to your shell configuration to keep it across sessions. Update with `git -C "$HOME/RecursiveServitorCLI" pull --ff-only`.

## Use from any project

```sh
schedule --file TASK.md codex "Implement the next step" 1 2
```

This queues generation 1 with two generations of descendants allowed. Omit the countdown for unlimited depth. Omit the starting generation to enter it interactively. Use `copilot` to select the other provider. Repeat `--file PATH` before the provider to include more text files. Relative paths resolve from your current directory, and contents are captured when queued.

Set the start time for an individual submission with `--at` before the provider. It accepts a quoted Linux `at` expression such as `"now + 5 minutes"` or `"09:30 tomorrow"`. The default is `"now + 1 minute"`.

Each executor can schedule multiple children with `schedule copilot "Review the changes"`. Children inherit the next generation and the remaining countdown. At zero the executor runs as a leaf.

## Jobs and continuations

A running executor can submit a command and choose which provider handles its result.

```sh
job dotnet build -c Release | schedule --at "now + 5 minutes" copilot --continue
```

The command runs in the submitting directory at the requested time. When it exits, the selected provider starts immediately, including on failure. Its prompt contains the caller’s original task and attached files, then the command, combined stdout and stderr, exit status, and a fresh RecursiveServitorCLI footer. Further jobs carry earlier results forward.

`job` writes the command and its arguments as a NUL-delimited stream. `schedule` queues them for later execution. Shell quoting preserves argument boundaries, including spaces and empty arguments. Each submission takes its own prompt snapshot so the caller can exit or schedule other jobs. A continuation counts as one child. A leaf cannot submit a job.

## Copilot permissions

Scheduled Copilot sessions run unattended. To approve all tools for jobs submitted from your current shell, export the setting before you schedule them:

```sh
export COPILOT_ALLOW_ALL=1
schedule copilot "Review the changes" 1 0
```

For a single job, prefix the `schedule` command with `COPILOT_ALLOW_ALL=1`. The queued job inherits the setting, and descendants can inherit it too. The value `1` auto-approves tools. The literal value `true` also trusts the working directory and loads its configured extensions and hooks.

For narrower permissions, open Copilot interactively in the target project and choose **don't ask again in this repo** when approving a tool. Copilot saves location-specific approvals in `~/.copilot/permissions-config.json` by default. To allow a command for one Copilot invocation, use `--allow-tool` with its shell command pattern.

[Copilot CLI permission guide](https://docs.github.com/en/copilot/how-tos/copilot-cli/use-copilot-cli/allowing-tools) · [CLI environment variables](https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-command-reference)
