import { spawn } from "node:child_process";
import { once } from "node:events";
import { createInterface } from "node:readline";
import { fileURLToPath } from "node:url";

export const cli = fileURLToPath(new URL("../../bin/servitor", import.meta.url));

export async function bounded(promise, ms, message) {
  let timer;
  try {
    return await Promise.race([
      promise,
      new Promise((_, reject) => {
        timer = setTimeout(() => reject(new Error(message)), ms);
      }),
    ]);
  } finally {
    clearTimeout(timer);
  }
}

export async function startServer(cwd, env) {
  const child = spawn(cli, ["web", "--port", "0"], {
    cwd, env, stdio: ["ignore", "pipe", "pipe"],
  });
  const lines = createInterface({ input: child.stdout });
  let stderr = "";
  child.stderr.setEncoding("utf8").on("data", chunk => {
    stderr = (stderr + chunk).slice(-4096);
  });
  const exited = new Promise((resolve, reject) => {
    child.once("error", reject);
    child.once("close", (code, signal) => resolve(signal ?? code));
  });
  const stop = async () => {
    if (child.exitCode === null && child.signalCode === null) child.kill();
    try {
      await bounded(exited, 3000, "Web fixture did not stop after SIGTERM");
    } catch (error) {
      if (child.exitCode !== null || child.signalCode !== null || !child.pid) throw error;
      child.kill("SIGKILL");
      await bounded(exited, 3000, "Web fixture did not stop after SIGKILL");
    }
  };
  try {
    const url = await bounded(Promise.race([
      once(lines, "line").then(([line]) => line),
      exited.then(result => { throw new Error("Web fixture exited before startup (" + result + ")"); }),
    ]), 15000, "Web fixture did not report its URL");
    if (!/^http:\/\/127\.0\.0\.1:[0-9]+$/.test(url)) throw new Error("Invalid web fixture URL " + url);
    return { url, stop };
  } catch (error) {
    await stop().catch(() => {});
    throw new Error(error.message + (stderr ? "\n" + stderr : ""), { cause: error });
  } finally {
    lines.close();
  }
}
