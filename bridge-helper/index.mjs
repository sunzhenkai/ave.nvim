#!/usr/bin/env node
// ave bridge helper: MCP stdio server + Neovim UDS client.
// 子命令 `ping` / `call <method> [json]` 用于无 agent 时手工排查链路。
import fs from "node:fs";
import net from "node:net";
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";

// 从 nvim 里 :Ave 起的 agent 带 WORKBENCH_SOCKET；从终端起的没带，靠自己找
const pinned = process.env.WORKBENCH_SOCKET;
let socketPath = pinned ?? null;
const DEFAULT_TIMEOUT_MS = 5000;

let seq = 0;
let conn = null;
let buf = "";
const pending = new Map();

function socket_dirs() {
  const dirs = [];
  if (process.env.XDG_RUNTIME_DIR) dirs.push(process.env.XDG_RUNTIME_DIR + "/ave");
  const state = process.env.XDG_STATE_HOME || (process.env.HOME ? process.env.HOME + "/.local/state" : null);
  if (state) dirs.push(state + "/nvim/run/ave");
  return dirs;
}

function real(path) {
  try {
    return fs.realpathSync(path);
  } catch {
    return path;
  }
}

// 只有答得出 editor.context 的才算活桥，避免捡到 nvim 退出后残留的 sock 文件
function probe(path) {
  return new Promise((resolve) => {
    const c = net.createConnection(path);
    let b = "";
    const finish = (v) => {
      clearTimeout(timer);
      c.destroy();
      resolve(v);
    };
    const timer = setTimeout(() => finish(null), 400);
    c.setEncoding("utf8");
    c.once("error", () => finish(null));
    c.on("connect", () => c.write(JSON.stringify({ jsonrpc: "2.0", id: "probe", method: "editor.context", params: {} }) + "\n"));
    c.on("data", (chunk) => {
      b += chunk;
      const i = b.indexOf("\n");
      if (i < 0) return;
      try {
        finish(JSON.parse(b.slice(0, i)).result ?? null);
      } catch {
        finish(null);
      }
    });
  });
}

// 优先 cwd 与 nvim 根目录一致的实例；只有一个活的且对不上时才用它，多个就拒绝猜
async function discover() {
  const socks = [];
  for (const dir of socket_dirs()) {
    try {
      for (const f of fs.readdirSync(dir)) {
        if (f.endsWith(".sock")) socks.push(dir + "/" + f);
      }
    } catch {
      // 目录不存在：这台机没开过 ave
    }
  }
  const cwd = real(process.cwd());
  const alive = [];
  for (const path of socks.slice(0, 8)) {
    const ctx = await probe(path);
    if (!ctx?.root) continue;
    const root = real(ctx.root);
    if (root === cwd) return path;
    alive.push({ path, root });
  }
  const near = alive.find((a) => cwd.startsWith(a.root + "/"));
  if (near) return near.path;
  return alive.length === 1 ? alive[0].path : null;
}

async function ensureSocket() {
  if (socketPath) return socketPath;
  socketPath = await discover();
  if (!socketPath) {
    throw new Error(
      "没找到 ave 桥：从 nvim 执行 :Ave open 启动，或设置 WORKBENCH_SOCKET（已扫 " + socket_dirs().join(", ") + "）",
    );
  }
  return socketPath;
}

async function connect() {
  if (conn) return conn;
  const path = await ensureSocket();
  return new Promise((resolve, reject) => {
    const c = net.createConnection(path);
    c.setEncoding("utf8");
    c.once("connect", () => {
      conn = c;
      resolve(c);
    });
    c.once("error", (e) => {
      // 发现的路径可能已被 nvim 重启换掉：下次调用重新找
      if (!pinned && socketPath === path) socketPath = null;
      reject(e);
    });
    c.on("data", (chunk) => {
      buf += chunk;
      let i;
      while ((i = buf.indexOf("\n")) >= 0) {
        const line = buf.slice(0, i).trim();
        buf = buf.slice(i + 1);
        if (!line) continue;
        let msg;
        try {
          msg = JSON.parse(line);
        } catch {
          continue;
        }
        const p = pending.get(msg.id);
        if (!p) continue;
        pending.delete(msg.id);
        if (msg.error) p.reject(new Error(msg.error.message ?? "bridge error"));
        else p.resolve(msg.result);
      }
    });
    c.on("close", () => {
      conn = null;
      buf = "";
      for (const p of pending.values()) p.reject(new Error("bridge disconnected"));
      pending.clear();
    });
  });
}

async function call(method, params = {}, timeoutMs = DEFAULT_TIMEOUT_MS) {
  const c = await connect();
  const id = String(++seq);
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      pending.delete(id);
      reject(new Error(`${method} timed out after ${timeoutMs}ms`));
    }, timeoutMs);
    pending.set(id, {
      resolve: (v) => {
        clearTimeout(timer);
        resolve(v);
      },
      reject: (e) => {
        clearTimeout(timer);
        reject(e);
      },
    });
    c.write(JSON.stringify({ jsonrpc: "2.0", id, method, params }) + "\n");
  });
}

const ok = (v) => ({ content: [{ type: "text", text: typeof v === "string" ? v : JSON.stringify(v, null, 2) }] });
const fail = (e) => ({ content: [{ type: "text", text: `ave bridge error: ${e.message ?? e}` }], isError: true });

async function run(method, params) {
  try {
    return ok(await call(method, params));
  } catch (e) {
    return fail(e);
  }
}

function readStdin() {
  return new Promise((resolve) => {
    let buf = "";
    process.stdin.setEncoding("utf8");
    process.stdin.on("data", (c) => (buf += c));
    process.stdin.on("end", () => resolve(buf));
    process.stdin.on("error", () => resolve(buf));
  });
}

// Claude Code PostToolUse hook: 从工具调用里取文件，把编辑器跟着移过去。
// 任何失败都不输出、不阻塞 agent。
async function hook() {
  try {
    const raw = await readStdin();
    if (!raw.trim()) return;
    const ev = JSON.parse(raw);
    const input = ev.tool_input ?? {};
    const file = input.file_path ?? input.notebook_path;
    if (!file) return;
    const params = { file, focus: false };
    if (Number.isInteger(input.offset) && input.offset > 0) params.line = input.offset;
    else if (Number.isInteger(input.line)) params.line = input.line;
    await call("editor.open", params, 2000);
  } catch {
    // 桥没起来或 nvim 已退出：静默
  }
}

const [sub, a, b] = process.argv.slice(2);

if (sub === "hook") {
  await hook();
  process.exit(0);
} else if (sub === "call" || sub === "ping") {
  const method = sub === "ping" ? "ping" : a;
  const params = sub === "ping" ? {} : b ? JSON.parse(b) : {};
  try {
    process.stdout.write(JSON.stringify(await call(method, params)) + "\n");
    process.exit(0);
  } catch (e) {
    process.stderr.write(String(e.message ?? e) + "\n");
    process.exit(1);
  }
} else {
  const server = new McpServer(
    { name: "ave", version: "0.1.0" },
    {
      instructions: [
        "This server is attached to the user's Neovim session. Reply in chat only by default: NEVER proactively or automatically call visible editor tools (editor_open, editor_tour, editor_highlight, or explore_path back/forward).",
        "Ordinary code Q&A, tracing/explaining call chains or business logic, debugging, locating implementations, file reads, searches, and edits (e.g., asking how a logic/flow works or where something is implemented) are NOT reasons to push to the editor — answer in chat only unless the user explicitly asks to use ave or the editor.",
        "Prefer editor_lsp over grep when you need a definition or all references: it uses the language server the user already has.",
        "Call editor_context before answering questions about 'this file', 'the current selection', or 'where the user is'.",
        "Call editor_open ONLY when the user explicitly asks to open, jump to, or locate code in ave or the editor (default focus=false; skip scattered editor_open calls when you already sent an editor_tour). Pass snippet (one stable unique line of code) together with line; it survives edits and tells you when a line number went stale.",
        "Call editor_tour ONLY when the user explicitly asks to send a flow/logic/call chain to ave or the editor, or explicitly asks for a walkthrough/tour in ave or the editor. When triggered, read first, then send the complete ordered list once before delivering your answer (file, line or line range, required depth, and a concise explanation) instead of narrating each hop. Always set block.depth accurately (0 for top-level backbone steps, 1/2/... for nested child calls or branch details) instead of flattening everything to 0, so the list indents hierarchically and the user can skim siblings with up/down or drill in/out with h/l. Do NOT write layer prefixes like '第 0 层·', 'L1:', or '[1]' in note — the UI already renders indentation, index, and line range. Only if the list is too long for one call, append the remaining blocks with append=true.",
        "Explicit prohibitions take precedence: if the user says not to use ave, call no ave tools; if the user only forbids opening the editor or a walkthrough, avoid visible editor operations while read-only editor_context and editor_lsp remain allowed.",
        "Work off the files already on disk in the workspace on its current git branch by default: never switch branches or copy files to a temp directory to make line numbers match. If the user explicitly asked to inspect another branch or worktree, you may pass its real on-disk absolute paths and note branch differences.",
      ].join(" "),
    },
  );

  server.tool(
    "editor_context",
    "Current Neovim state: file, cursor, visual selection, filetype, workspace root, git branch.",
    {},
    () => run("editor.context", {}),
  );

  server.tool(
    "editor_open",
    "Open a file in Neovim ONLY when the user explicitly asks to open, jump to, or locate code in ave/the editor (never during ordinary reads, edits, or code Q&A). Set focus=false (default) to keep the user's cursor where it is.",
    {
      file: z.string().describe("Absolute path, or path relative to the workspace root"),
      line: z.number().int().positive().optional().describe("1-based target line"),
      end_line: z.number().int().positive().optional().describe("1-based last line to highlight"),
      snippet: z.string().optional().describe("Stable code text expected on the target line; used to re-locate and detect staleness"),
      focus: z.boolean().optional().describe("Move the user's cursor into the target window"),
    },
    (args) => run("editor.open", args),
  );

  server.tool(
    "editor_lsp",
    "Ask the editor's language server instead of grepping: definition, references, implementations, or document symbols. Returns file/line items. Fails when no LSP client is attached, in which case fall back to plain search.",
    {
      kind: z.enum(["definition", "references", "implementations", "symbols"]).default("definition"),
      file: z.string().optional().describe("Defaults to the current buffer"),
      line: z.number().int().positive().optional().describe("1-based; defaults to the cursor line"),
      column: z.number().int().positive().optional(),
      limit: z.number().int().positive().optional().describe("Max items, default 50"),
    },
    (args) => run("editor.lsp", args),
  );

  server.tool(
    "editor_highlight",
    "Highlight a line range in a file without moving the cursor. Call ONLY when the user explicitly asks to highlight/mark code in ave/the editor.",
    {
      file: z.string().optional().describe("Defaults to the current buffer's file"),
      start_line: z.number().int().positive(),
      end_line: z.number().int().positive(),
    },
    (args) => run("editor.highlight", args),
  );

  const PATH_METHOD = { list: "explore.path", back: "explore.back", forward: "explore.forward" };

  server.tool(
    "explore_path",
    "Shared exploration path: every file you opened is one hop. mode=list returns the hops (read-only); back/forward move the user along them (call back/forward ONLY when explicitly asked to navigate in ave/the editor).",
    {
      mode: z
        .enum(["list", "back", "forward"])
        .optional()
        .describe("Defaults to list"),
    },
    (args) => run(PATH_METHOD[args.mode ?? "list"], {}),
  );

  server.tool(
    "editor_tour",
    "Push an ordered hierarchical multi-file walkthrough (tree-indented loclist of blocks plus explanations pinned above the code). Call ONLY when the user explicitly asks to send a flow/logic to ave/the editor or requests a walkthrough/tour in ave/the editor — NEVER call proactively for ordinary code explanation or Q&A. Set depth on every block (0=top-level, 1/2/...=nested child steps) so the UI indents by level and supports sibling/parent/child navigation; never prefix note with '第 N 层·' or line numbers.",
    {
      title: z.string().optional().describe("Short name of the flow, e.g. '下单校验链路'"),
      append: z
        .boolean()
        .optional()
        .describe("Append to the tour that is already shown instead of replacing it; use only when one call cannot carry the whole flow"),
      blocks: z
        .array(
          z.object({
            file: z.string().describe("Absolute path or path relative to the workspace root"),
            line: z.number().int().positive().optional().describe("1-based first line of the block"),
            end_line: z.number().int().positive().optional().describe("1-based last line of the block"),
            depth: z
              .number()
              .int()
              .min(0)
              .describe("Required nesting level: 0 for top-level flow, 1/2/... for nested child calls or sub-steps (UI indents automatically)"),
            note: z
              .string()
              .describe("Concise explanation of why this block matters; do NOT add layer/level/line prefixes like '第 0 层·'"),
          }),
        )
        .min(1)
        .describe("Ordered blocks in preorder; every block must set depth for tree indentation and h/l navigation"),
    },
    (args) => run("tour.set", { title: args.title, blocks: args.blocks, append: args.append }),
  );

  await server.connect(new StdioServerTransport());
}
