# SimpleOrc

Schedule a Codex or Copilot CLI executor to run one minute later in the current directory. On Linux, install `at`, start `atd`, and make sure your chosen CLI is on PATH and signed in.

## Setup

```sh
git clone https://github.com/Serdan/SimpleOrc.git "$HOME/SimpleOrc"
export PATH="$HOME/SimpleOrc:$PATH"
```

Add the export line to your shell configuration to keep it across sessions. Update with `git -C "$HOME/SimpleOrc" pull --ff-only`.

## Use from any project

```sh
schedule --file TASK.md codex "Implement the next step" 1 2
```

This queues generation 1 with two generations of descendants allowed. Omit the countdown for unlimited depth. Omit the starting generation to enter it interactively. Use `copilot` to select the other provider. Repeat `--file PATH` before the provider to include more text files. Relative paths resolve from your current directory, and contents are captured when queued.

Each executor can schedule multiple children with `schedule copilot "Review the changes"`. Children inherit the next generation and the remaining countdown. At zero the executor runs as a leaf.
