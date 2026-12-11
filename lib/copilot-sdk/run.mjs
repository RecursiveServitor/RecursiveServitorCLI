import { spawnSync } from "node:child_process";
import { readFileSync, realpathSync, writeFileSync } from "node:fs";
import { isAbsolute, relative, sep } from "node:path";
import { fileURLToPath } from "node:url";

const codec = fileURLToPath(new URL("../structured-result", import.meta.url));
const installDir = fileURLToPath(new URL(".", import.meta.url));
const env = process.env;
const checkReceipt = env.SERVITOR_WORKFLOW_CHECK_RECEIPT;

function convert(operation, input) {
  const result = spawnSync("perl", [codec, operation, env.SERVITOR_RESULT_CONTRACT], {
    encoding: "utf8",
    input,
    maxBuffer: 8 * 1024 * 1024,
  });
  if (result.error) throw result.error;
  if (result.status !== 0) throw new Error(result.stderr.trim() || "Structured result conversion failed.");
  return result.stdout;
}

async function main() {
  if (!env.SERVITOR_RESULT_CONTRACT || /^\s*[\[{]/.test(env.SERVITOR_RESULT_CONTRACT)) {
    throw new Error("SERVITOR_RESULT_CONTRACT must be a result-contract file path; pass inline JSON through schedule --result-contract.");
  }
  const responseSchema = JSON.parse(convert("schema"));
  if (checkReceipt) {
    writeFileSync(checkReceipt, JSON.stringify({ status: "exercised", detail: "Copilot SDK parsed the result contract before launching a provider." }), { mode: 0o600 });
    return;
  }
  let sdk;
  try {
    sdk = await import("@microsoft/copilot-sdk");
  } catch (error) {
    if (error.code === "ERR_MODULE_NOT_FOUND" && error.message.includes("'@microsoft/copilot-sdk'")) {
      throw new Error(`Install the Copilot adapter's pinned SDK with npm ci --prefix ${JSON.stringify(installDir)}`);
    }
    throw error;
  }
  const [cli, promptOption] = process.argv.slice(2);
  const prompt = promptOption ?? readFileSync(0, "utf8");
  const workingDirectory = process.cwd();
  // Prompt-mode approval flags are applied through the SDK in server mode.
  const { COPILOT_ALLOW_ALL: allowAllSetting, COPILOT_ASSISTED_APPROVAL: assistedSetting, ...runtimeEnv } = env;
  const recovering = env.SERVITOR_RECOVERY === "1";
  const readOnly = recovering || env.SERVITOR_READ_ONLY === "1";
  const allowAll = !readOnly && (allowAllSetting === "1" || allowAllSetting === "true");
  const assisted = !readOnly && (assistedSetting === "1" || assistedSetting === "true");
  const filesystem = {
    ...(!readOnly && env.SERVITOR_COPILOT_ADD_DIR ? { additionalDirectories: [env.SERVITOR_COPILOT_ADD_DIR] } : {}),
    ...(allowAll && allowAllSetting === "true" ? { trustWorkingDirectory: "session" } : {}),
  };
  const client = new sdk.CopilotClient({
    mode: "coding-agent",
    runtime: sdk.RuntimeConnection.forSpawnedStdio({ path: cli, workingDirectory, env: runtimeEnv }),
    github: { useLoggedInUser: true },
  });
  let session;
  try {
    session = await client.createSession({
      workingDirectory,
      filesystem,
      ...(readOnly ? { tools: { availableTools: recovering ? [] : ["view", "glob", "grep"] } } : {}),
      ...(env.COPILOT_MODEL ? { model: env.COPILOT_MODEL } : {}),
      ...(env.SERVITOR_COPILOT_REASONING_EFFORT
        ? { inference: { reasoningEffort: env.SERVITOR_COPILOT_REASONING_EFFORT } } : {}),
      permissions: {
        ...(assisted ? { mode: "assisted" } : allowAll ? { mode: "allow-all" } : {}),
        onRequest: (request) => {
          if (readOnly && !recovering && request?.kind === "read" &&
              !request.managedApprovalRequired && !request.requestSandboxBypass) {
            try {
              const name = relative(workingDirectory, realpathSync(request.path));
              if (!isAbsolute(name) && name !== ".." && !name.startsWith(".." + sep))
                return { kind: "approved" };
            } catch {
              // Missing or inaccessible files need no additional authority.
            }
          }
          return { kind: "reject", feedback: "This scheduled run cannot request operator approval." };
        },
      },
    });
    if (env.SERVITOR_PROGRESS && typeof session.on === "function") {
      // Report lifecycle events without copying arguments, reasoning, or results.
      session.on((event) => {
        const label = {
          "tool.execution_start": "Calling a tool",
          "tool.execution_complete": "Tool finished",
        }[event.type];
        if (typeof label === "string")
          spawnSync(env.SERVITOR_PROGRESS, [label], { stdio: "ignore" });
      });
    }
    // Servitor owns the lifetime of the scheduled process.
    const message = await session.sendAndWait({ prompt, responseSchema }, 2_147_483_647);
    const raw = message?.data?.content;
    let result;
    try {
      if (typeof raw !== "string" || !raw.trim()) throw new Error("Copilot returned no structured answer.");
      result = convert("normalize", raw);
    } catch (error) {
      // An invalid answer from a completed turn is a result failure, not a launch to replay.
      writeFileSync(env.SERVITOR_RESULT_FILE, "", { mode: 0o600 });
      if (typeof raw === "string") process.stdout.write(raw + "\n");
      process.stderr.write(error.message + "\n");
      return;
    }
    writeFileSync(env.SERVITOR_RESULT_FILE, result, { mode: 0o600 });
    process.stdout.write(result);
  } finally {
    try {
      await session?.disconnect();
    } finally {
      await client.stop();
    }
  }
}

try {
  await main();
} catch (error) {
  if (checkReceipt)
    writeFileSync(checkReceipt, JSON.stringify({ status: "failed", detail: error.message }), { mode: 0o600 });
  process.stderr.write(`Copilot: ${error.message}\n`);
  process.exitCode = 1;
}
