import http from "node:http";
import { spawn } from "node:child_process";
import { readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";

const cli = fileURLToPath(new URL("../bin/servitor", import.meta.url));
const root = new URL("./public/", import.meta.url);
const assets = new Map([
  ["/", ["index.html", "text/html"]],
  ["/app.js", ["app.js", "text/javascript"]],
  ["/style.css", ["style.css", "text/css"]],
  ["/document.js", ["document.js", "text/javascript"]],
  ["/execution.js", ["execution.js", "text/javascript"]],
]);
const args = process.argv.slice(2);
if (args.length === 1 && args[0] === "--help") {
  console.log("Usage: servitor web [--port PORT]");
  process.exit(0);
}
if (
  args.length &&
  (args.length !== 2 ||
    args[0] !== "--port" ||
    !/^\d+$/.test(args[1]) ||
    Number(args[1]) > 65535)
) {
  console.error("Usage: servitor web [--port PORT]");
  process.exit(2);
}
class ApiError extends Error {
  constructor(status, code, message) {
    super(message);
    this.status = status;
    this.code = code;
  }
}
const invalid = (message) => new ApiError(400, "invalid_input", message);
function call(args, input = "") {
  return new Promise((resolve, reject) => {
    const child = spawn(cli, args, {
      env: { ...process.env, SERVITOR_API_ERRORS: "1" },
      stdio: ["pipe", "pipe", "pipe"],
    });
    const chunks = [];
    let errors = "",
      size = 0;
    child.on("error", reject);
    child.stderr.setEncoding("utf8").on("data", (part) => {
      errors = (errors + part).slice(-4096);
    });
    child.stdout.on("data", (part) => {
      size += part.length;
      if (size > 32 * 1024 * 1024) {
        child.kill();
        reject(new Error("CLI output exceeded limit"));
        return;
      }
      chunks.push(part);
    });
    child.stdin.on("error", (e) => {
      if (e.code !== "EPIPE") reject(e);
    });
    child.stdin.end(input);
    child.on("close", (code) => {
      if (code !== 0) {
        const known = {
          44: [404, "not_found", "This record does not exist in this project."],
          49: args[0] === "resume" ? [409, "controller_draining", errors.trim()] : [
            409,
            "conflict",
            "The decision conflicts with the recorded visit.",
          ],
          65: [422, "git_required", "Implementation requires a Git checkout with an existing commit."],
          66: [422, "actualization_enabled", "Servitor plans work for this spec automatically from its obligations."],
          67: [409, "planning_retry_conflict", errors.trim() || "This planning attempt can no longer be retried."],
          68: [422, "invalid_decision_response", errors.trim() || "Invalid decision response."],
          69: [409, "composer_conflict", errors.trim() || "The composer destination changed."],
          75: [503, "busy", "Project storage is busy. Retry this request."],
          78: [
            503,
            "project_unavailable",
            "Cannot open the Git project from this directory. Run git status to diagnose the checkout, or start Servitor from a different project directory.",
          ],
        };
        if (known[code]) reject(new ApiError(...known[code]));
        else {
          console.error(errors);
          reject(new Error("The CLI command failed."));
        }
        return;
      }
      try {
        const raw = Buffer.concat(chunks).toString("utf8").trim();
        resolve(raw ? raw.split("\n").map((line) => JSON.parse(line)) : []);
      } catch (e) {
        reject(e);
      }
    });
  });
}
function string(v, name) {
  if (typeof v !== "string" || !v.trim() || v.includes("\0"))
    throw invalid("Expected " + name);
  return v;
}
function number(v, min) {
  if (!Number.isSafeInteger(v) || v < min)
    throw invalid("Invalid revision or sequence");
  return String(v);
}
async function body(req) {
  let bytes = 0;
  const parts = [];
  for await (const part of req) {
    bytes += part.length;
    if (bytes > 4 * 1024 * 1024)
      throw new ApiError(413, "too_large", "Submission exceeds 4 MiB.");
    parts.push(part);
  }
  try {
    const obj = JSON.parse(Buffer.concat(parts));
    if (obj && typeof obj === "object" && !Array.isArray(obj)) return obj;
  } catch {}
  throw invalid("Expected a JSON object");
}
async function api(req, url) {
  let parts;
  try {
    parts = url.pathname.split("/").slice(2).map(decodeURIComponent);
  } catch {
    throw invalid("Invalid URL encoding");
  }
  const [resource, id, op, rev] = parts;
  const one = async (...args) => (await call(args))[0];
  if (req.method === "GET") {
    if (resource === "graph" && parts.length === 1)
      return one("telos", "graph");
    if (resource === "composer" && parts.length === 1)
      return one("project", "composer");
    if (resource === "nodes" && parts.length === 2)
      return one("telos", "graph", "--node", id);
    if (resource === "runs" && op === "progress" && parts.length === 3) {
      const uuid = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/;
      const attempt = url.searchParams.get("attempt") ?? "latest";
      const cursor = url.searchParams.get("after") ?? "0";
      if (!uuid.test(id) || (attempt !== "latest" && !uuid.test(attempt)) ||
          !/^\d{1,6}$/.test(cursor) || Number(cursor) > 262144)
        throw invalid("Invalid run, provider attempt, or progress cursor.");
      return one("run", "progress", id, attempt, cursor);
    }
    if (resource === "decisions" && parts.length === 2)
      return one("workflow", "decision", "show", "--id", id);
    if (resource === "interviews" && parts.length === 2)
      return one(
        "telos",
        "interview",
        "show",
        "--id",
        id,
        ...(url.searchParams.get("history") === "1" ? ["--history"] : []),
      );
    if (resource === "specs" && parts.length === 1)
      return (await call(["telos", "spec", "list"])).map(
        ({ id, title, current_revision }) => ({ id, title, current_revision }),
      );
    if (resource === "specs" && parts.length === 4 && op === "revisions")
      return one(
        "telos",
        "spec",
        "show",
        "--id",
        id,
        "--revision",
        number(Number(rev), 1),
      );
  } else if (req.method === "POST" && ["composer", "controller", "interviews", "implementations", "actualizations", "decisions", "workflow"].includes(resource)) {
    if (req.headers.origin !== "http://" + req.headers.host)
      throw new ApiError(403, "origin", "Unexpected request origin.");
    if (req.headers["content-type"]?.split(";")[0] !== "application/json")
      throw new ApiError(415, "content_type", "Expected application/json.");
    if (req.headers["x-servitor-project"] !== projectId)
      throw new ApiError(
        409,
        "project_changed",
        "This server now serves a different project.",
      );
    const b = await body(req);
    if (resource === "controller" && parts.length === 1) {
      if (typeof b.paused !== "boolean" || Object.keys(b).length !== 1)
        throw invalid("Expected a boolean paused state.");
      return one(b.paused ? "pause" : "resume");
    }
    if (resource === "composer") {
      if (parts.length !== 1) throw new ApiError(404, "not_found", "Unknown route.");
      return (await call(["project", "composer", "--file", "-"], JSON.stringify(b)))[0];
    }
    if (resource === "decisions") {
      if (parts.length !== 3 || op !== "response") throw new ApiError(404, "not_found", "Unknown route.");
      number(b.expected, 0);
      string(b.choice, "decision choice");
      string(b.operation_id, "operation id");
      if (b.subject !== undefined) string(b.subject, "decision subject");
      if (b.text !== undefined) string(b.text, "decision text");
      if (Object.keys(b).some((field) => !["expected", "choice", "operation_id", "subject", "text"].includes(field)))
        throw invalid("Unknown decision response field");
      const [receipt] = await call(["workflow", "decision", "respond", "--id", id, "--file", "-"], JSON.stringify(b));
      return receipt;
    }
    if (resource === "workflow") {
      const [, collection, action, verb] = parts;
      if (parts.length !== 4 || collection !== "nodes" || verb !== "retry")
        throw new ApiError(404, "not_found", "Unknown route.");
      const uuid = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/;
      if (![action, b.attempt, b.operation_id].every((field) => typeof field === "string" && uuid.test(field)) ||
          Object.keys(b).some((field) => !["attempt", "expected", "operation_id"].includes(field)))
        throw invalid("Expected an action ID, attempt ID, visit, and operation ID.");
      const [receipt] = await call(["workflow", "retry", "--id", action, "--attempt", b.attempt,
        "--expected", number(b.expected, 0), "--operation-id", b.operation_id]);
      return receipt;
    }
    if (resource === "actualizations") {
      if (parts.length !== 3 || op !== "retry") throw new ApiError(404, "not_found", "Unknown route.");
      if (Object.keys(b).length || !/^(?:actualization-[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}|subscription-[a-f0-9]{64})$/.test(id))
        throw invalid("Expected an actualization instance ID and an empty request.");
      return one("actualization", "retry", "--instance", id);
    }
    if (resource === "implementations") {
      if (parts.length !== 1) throw new ApiError(404, "not_found", "Unknown route.");
      const operation = string(b.operation_id, "operation id");
      if (!/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(operation))
        throw invalid("Expected a UUID operation id");
      try {
        return await one("telos", "implement",
          "--spec-id", string(b.spec_id, "spec id"),
          "--spec-revision", number(b.spec_revision, 1),
          "--operation-id", operation);
      } catch (error) {
        if (error.status === 409)
          throw new ApiError(409, "implementation_conflict", "This implementation request is already pinned to another spec revision.");
        throw error;
      }
    }
    if (parts.length === 1) {
      if (
        (b.title !== undefined) === (b.spec_id !== undefined) ||
        (b.expected_revision !== undefined) !== (b.spec_id !== undefined)
      )
        throw invalid("Supply a title or a pinned spec");
      string(b.id, "id");
      string(b.brief, "brief");
      if (b.spec_id !== undefined) {
        string(b.spec_id, "spec id");
        number(b.expected_revision, 1);
      } else string(b.title, "title");
      return (await call(["project", "brief", "--file", "-"], JSON.stringify(b)))[0];
    }
    if (parts.length === 3 && op === "archive")
      return one(
        "telos",
        "interview",
        "archive",
        "--id",
        id,
        "--expected",
        number(b.expected, 0),
      );
    const field = {
      answer: "answer",
      "request-changes": "changes",
      approve: "draft_revision",
    }[op];
    if (parts.length === 3 && typeof field === "string") {
      const value = string(b[field], field);
      const opts = [
        "telos",
        "interview",
        op,
        "--id",
        id,
        "--expected",
        number(b.expected, 0),
        "--operation-id",
        string(b.operation_id, "operation id"),
      ];
      if (op === "approve") opts.push("--draft-revision", value);
      else opts.push("--" + field + "-file", "-");
      return (await call(opts, op === "approve" ? "" : value))[0];
    }
  }
  throw new ApiError(404, "not_found", "Unknown route.");
}
const server = http.createServer(async (req, res) => {
  try {
    const port = server.address().port;
    if (!["127.0.0.1:" + port, "localhost:" + port].includes(req.headers.host))
      throw new ApiError(403, "host", "Unexpected host.");
    const url = new URL(req.url, "http://127.0.0.1");
    res.setHeader("X-Content-Type-Options", "nosniff");
    res.setHeader("Cache-Control", "no-store");
    if (url.pathname.startsWith("/api/")) {
      const result = await api(req, url);
      res.setHeader("Content-Type", "application/json; charset=utf-8");
      res.end(JSON.stringify(result));
      return;
    }
    const asset = assets.get(url.pathname);
    if (req.method !== "GET" || !asset)
      throw new ApiError(404, "not_found", "Unknown resource.");
    res.setHeader(
      "Content-Security-Policy",
      "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; object-src 'none'; frame-ancestors 'none'; base-uri 'none'",
    );
    res.setHeader("Content-Type", asset[1] + "; charset=utf-8");
    res.end(await readFile(new URL(asset[0], root)));
  } catch (e) {
    res.writeHead(e.status ?? 500, {
      "Content-Type": "application/json",
      "Cache-Control": "no-store",
    });
    res.end(
      JSON.stringify({
        code: e.code ?? "internal",
        message: e.status ? e.message : "The request could not be completed.",
      }),
    );
    if (!e.status) console.error(e.message);
  }
});
server.on("error", (e) => {
  console.error(e.message);
  process.exitCode = 1;
});
let projectId;
try {
  const [graph] = await call(["telos", "graph"]);
  projectId = graph.project;
} catch (error) {
  console.error("servitor web: " + error.message);
  process.exit(1);
}
server.listen(Number(args[1] ?? 4317), "127.0.0.1", () =>
  console.log("http://127.0.0.1:" + server.address().port),
);
