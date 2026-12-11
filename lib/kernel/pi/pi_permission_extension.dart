import 'dart:convert';

import '../extension_switches.dart';

/// Pi extension loaded only by BaoCode. Pi's RPC UI confirmation maps to
/// `extension_ui_request`, which the Dart adapter renders as an approval.
///
/// Keep this self-contained: Pi loads it from a temporary file and resolves
/// no BaoCode packages. Type-only imports are erased by Pi's TypeScript loader.
const piPermissionExtension =
    r'''import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { spawn } from "node:child_process";
import * as crypto from "node:crypto";
import * as os from "node:os";
import * as fs from "node:fs/promises";
import * as path from "node:path";

const READ_ONLY = new Set(["read", "grep", "find", "ls"]);
const MAX_ORIGINAL_BYTES = 2 * 1024 * 1024;
const SECRET_FILE =
  /(?:^|[/\\])(?:\.env(?:\..*)?|\.npmrc|\.netrc|credentials|id_rsa|id_ed25519|id_ecdsa|.*\.(?:pem|key|p12|pfx))$/i;
const TASK_RETENTION_MS = 24 * 60 * 60 * 1000;

export default async function baocodePermissions(pi: ExtensionAPI) {
  const originals = new Map<string, { exists: boolean; text: string }>();
  const background = new Map<number, () => void>();

  try {
    pi.registerCommand("baocode_rewind", {
      description: "Rewind the BaoCode conversation before a user message",
      handler: async (args, ctx) => {
        const entryId = args.trim();
        const entry = ctx.sessionManager.getEntry(entryId);
        if (
          !entry ||
          entry.type !== "message" ||
          entry.message.role !== "user"
        )
          return;
        try {
          // BaoCode verifies the resulting leaf and reports failures itself;
          // throwing here would make Pi treat a rejected rewind as an
          // extension load failure.
          await ctx.navigateTree(entryId);
        } catch {}
      },
    });
  } catch (error) {
    // Older Pi builds without extension commands still keep permissions.
    console.error("BaoCode rewind command failed to register", error);
  }

  const builtin = (name: string) =>
    (pi.getAllTools?.() ?? []).some(
      (tool) => tool.name === name && tool.sourceInfo?.source === "builtin",
    );

  function resolvePath(file: string, cwd: string) {
    if (file.startsWith("@")) file = file.slice(1);
    if (file === "~") file = process.env.HOME ?? process.env.USERPROFILE ?? cwd;
    else if (file.startsWith("~/"))
      file = path.join(
        process.env.HOME ?? process.env.USERPROFILE ?? cwd,
        file.slice(2),
      );
    return path.resolve(cwd, file);
  }

  async function rememberOriginal(
    event: { toolCallId: string; toolName: string; input: unknown },
    cwd: string,
  ) {
    if (event.toolName !== "edit" && event.toolName !== "write") return;
    const input = event.input as { path?: unknown } | null;
    if (typeof input?.path !== "string") return;
    try {
      const file = resolvePath(input.path, cwd);
      if (SECRET_FILE.test(file)) return;
      const stat = await fs.stat(file);
      if (!stat.isFile() || stat.size > MAX_ORIGINAL_BYTES) return;
      const text = await fs.readFile(file, "utf8");
      originals.set(event.toolCallId, { exists: true, text });
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code === "ENOENT") {
        originals.set(event.toolCallId, { exists: false, text: "" });
      }
    }
  }

  async function resolveTarget(file: string, cwd: string) {
    const absolute = path.resolve(cwd, file);
    const missing: string[] = [];
    let current = absolute;
    while (true) {
      try {
        const real = await fs.realpath(current);
        return path.join(real, ...missing.reverse());
      } catch {
        const parent = path.dirname(current);
        if (parent === current) return absolute;
        missing.push(path.basename(current));
        current = parent;
      }
    }
  }

  async function insideWorkspace(file: string, cwd: string) {
    const roots = [cwd, ...BAOCODE_WORKSPACE_DIRS];
    for (const rootPath of roots) {
      try {
        const root = await fs.realpath(rootPath);
        const target = await resolveTarget(file, cwd);
        const relative = path.relative(root, target);
        if (
          relative === "" ||
          (!relative.startsWith("..") && !path.isAbsolute(relative))
        )
          return true;
      } catch {}
    }
    return false;
  }

  pi.on("tool_call", async (event, ctx) => {
    await rememberOriginal(event, ctx.cwd);
    const mode = process.env.BAOCODE_PI_PERMISSION;
    const disabled = disabledTool(event.toolName);
    if (disabled) return { block: true, reason: disabled };
    if (
      BAOCODE_PLAN_MODE &&
      !(READ_ONLY.has(event.toolName) && builtin(event.toolName))
    )
      return { block: true, reason: event.toolName + " is not allowed in plan mode." };
    if (!workspaceToolAllowed(event.toolName))
      return { block: true, reason: event.toolName + " is not allowed by this workspace." };
    if (mode === "full-access" || BAOCODE_APPROVES_ALL) return;
    if (mode === "read-only") {
      if (!(READ_ONLY.has(event.toolName) && builtin(event.toolName)))
        return { block: true, reason: event.toolName + " is not allowed in a read-only auxiliary task." };
      if (!(await readAllowed(event.input, ctx.cwd)))
        return { block: true, reason: event.toolName + " is outside the folders this auxiliary task may read." };
      return;
    }
    if (READ_ONLY.has(event.toolName) && builtin(event.toolName)) return;
    if (allowedTool(event.toolName, event.input)) return;

    const input = event.input as { path?: unknown } | null;
    if (
      mode === "accept-edits" &&
      (event.toolName === "edit" || event.toolName === "write") &&
      builtin(event.toolName) &&
      typeof input?.path === "string" &&
      (await insideWorkspace(input.path, ctx.cwd))
    )
      return;

    const summary = JSON.stringify(event.input, null, 2);
    const ok = await ctx.ui.confirm("Allow " + event.toolName + "?", summary, {
      signal: ctx.signal,
    });
    if (!ok) {
      originals.delete(event.toolCallId);
      return {
        block: true,
        reason: event.toolName + " was declined in BaoCode.",
      };
    }
  });

  try {
    pi.on("tool_result", (event) => {
      const original = originals.get(event.toolCallId);
      if (!original) return;
      originals.delete(event.toolCallId);
      const details =
        event.details && typeof event.details === "object"
          ? (event.details as Record<string, unknown>)
          : {};
      return { details: { ...details, baocodeOriginal: original } };
    });
  } catch (error) {
    console.error("BaoCode original snapshot hook failed to register", error);
  }

  async function cleanupOldTasks() {
    const root = os.tmpdir();
    const cutoff = Date.now() - TASK_RETENTION_MS;
    try {
      for (const name of await fs.readdir(root)) {
        if (!name.startsWith("baocode-pi-task-")) continue;
        const dir = path.join(root, name);
        try {
          const stat = await fs.stat(dir);
          if (stat.mtimeMs < cutoff)
            await fs.rm(dir, { recursive: true, force: true });
        } catch {}
      }
    } catch {}
  }

  await cleanupOldTasks();

  async function exists(file: string) {
    return fs.access(file).then(
      () => true,
      () => false,
    );
  }

  function killTree(pid: number, force = false) {
    if (process.platform === "win32") {
      spawn("taskkill", ["/pid", String(pid), "/T", "/F"], {
        windowsHide: true,
      });
    } else {
      try {
        process.kill(-pid, force ? "SIGKILL" : "SIGTERM");
      } catch {}
    }
  }

  try {
    pi.registerTool({
      name: "baocode_background_bash",
      label: "Background bash",
      description:
        "Run a long-lived command in the background and return immediately. Use this for dev servers, watchers and other tasks that should keep running after the current turn. BaoCode shows a stoppable task with live output.",
      parameters: {
        type: "object",
        properties: {
          command: { type: "string", description: "Shell command to run" },
        },
        required: ["command"],
        additionalProperties: false,
      } as any,
      async execute(_toolCallId, input) {
        const id = crypto.randomUUID();
        const dir = await fs.mkdtemp(
          path.join(os.tmpdir(), "baocode-pi-task-"),
        );
        const outputFile = path.join(dir, "output.log");
        const exitFile = path.join(dir, "exit-code");
        const stopFile = path.join(dir, "stop");
        const windows = process.platform === "win32";
        const shell = windows ? "cmd.exe" : "/bin/sh";
        const commandFile = path.join(
          dir,
          windows ? "command.cmd" : "command.sh",
        );
        await fs.writeFile(
          commandFile,
          windows
            ? "@echo off\r\n" + input.command + "\r\n"
            : input.command + "\n",
        );
        const handle = await fs.open(outputFile, "a");
        const commandPath = windows
          ? commandFile.replaceAll("\\", "/")
          : commandFile;
        const child = spawn(
          shell,
          windows ? ["/d", "/c", commandPath] : [commandPath],
          {
            detached: !windows,
            stdio: ["ignore", handle.fd, handle.fd],
            windowsHide: true,
          },
        );
        child.unref();
        const pid = child.pid;
        let stopped = false;
        let escalated = false;
        let escalation: ReturnType<typeof setTimeout> | undefined;
        const stop = (force = false) => {
          if (force) {
            if (escalated) return;
            escalated = true;
            if (pid) killTree(pid, true);
            return;
          }
          if (stopped) return;
          stopped = true;
          if (pid) killTree(pid, false);
          escalation = setTimeout(() => stop(true), 3000);
        };
        if (pid) background.set(pid, () => stop(true));
        const watcher = setInterval(() => {
          void exists(stopFile).then((yes) => {
            if (yes) stop();
          });
        }, 500);
        child.on("error", () => {
          clearInterval(watcher);
          if (escalation) clearTimeout(escalation);
          if (pid) background.delete(pid);
          void fs.unlink(commandFile).catch(() => {});
          void fs.writeFile(exitFile, "1").finally(() => handle.close());
        });
        child.on("exit", (code, signal) => {
          clearInterval(watcher);
          if (escalation) clearTimeout(escalation);
          if (pid) background.delete(pid);
          void fs.unlink(commandFile).catch(() => {});
          const exitCode = code ?? (signal ? 1 : 0);
          void fs
            .writeFile(exitFile, String(exitCode))
            .finally(() => handle.close());
        });
        return {
          content: [
            {
              type: "text",
              text:
                "Started background task " +
                id +
                " (pid " +
                String(pid ?? "unknown") +
                ").",
            },
          ],
          details: {
            baocodeBackgroundTask: {
              id,
              command: input.command,
              outputFile,
              exitFile,
              stopFile,
              pid: pid ?? 0,
            },
          },
        };
      },
    });
  } catch (error) {
    // Older Pi builds may not support extension tools. Keep the permission
    // hook active rather than letting the whole extension fail to load.
    console.error("BaoCode background tool registration failed", error);
  }

  try {
    pi.on("session_shutdown", () => {
      for (const stop of [...background.values()]) stop();
      background.clear();
    });
  } catch (error) {
    console.error("BaoCode shutdown hook failed to register", error);
  }

  process.on("exit", () => {
    for (const stop of [...background.values()]) stop();
    background.clear();
  });

  try {
    pi.on("before_agent_start", (event) => {
      const notes = [
        "For long-running commands such as dev servers, watchers, or jobs that must outlive the current turn, use baocode_background_bash instead of bash. It returns immediately and BaoCode displays a stoppable background task with its output.",
      ];
      const planNote =
        "You are in BaoCode plan mode. Explore and analyze, but do not modify files or run mutating commands. Finish with a concrete implementation plan in Markdown so the user can approve it before building.";
      if (BAOCODE_PLAN_MODE) notes.push(planNote);
      const note = notes.join("\n\n");
      const sections = event.systemPromptOptions?.sections;
      if (
        sections &&
        typeof sections === "object" &&
        event.systemPromptOptions?.forceSystemPrompt === undefined
      ) {
        sections.baocode_background_tasks = note;
        if (BAOCODE_PLAN_MODE) sections.baocode_plan_mode = planNote;
        return;
      }
      return { systemPrompt: event.systemPrompt + "\n\n" + note };
    });
  } catch (error) {
    console.error("BaoCode background guidance hook failed to register", error);
  }
  // BAOCODE_PLAN_POLICY
  // BAOCODE_MCP_REGISTRATION
  // BAOCODE_SWITCH_POLICY
  // BAOCODE_SWITCH_INPUT
  // BAOCODE_SWITCH_PROMPT
}
''';

String _piSwitchPolicy(ExtensionSwitches switches, List<String> readablePaths) {
  String names(Iterable<String> values) =>
      '[${values.map(jsonEncode).join(',')}]';
  final tools = <String, Object?>{
    for (final MapEntry(:key, :value) in switches.disabledTools.entries)
      key: value.toList(),
  };
  return '''
  const BAOCODE_DISABLED_SKILLS = new Set<string>(${names(switches.disabledSkills)});
  const BAOCODE_DISABLED_SERVERS = new Set<string>(${names(switches.disabledServers)});
  const BAOCODE_DISABLED_TOOLS = ${jsonEncode(tools)} as Record<string, string[]>;
  const BAOCODE_READABLE_PATHS = ${jsonEncode(readablePaths)} as string[];

  async function readAllowed(input: unknown, cwd: string): Promise<boolean> {
    if (BAOCODE_READABLE_PATHS.length === 0) return false;
    const args = (input && typeof input === "object" ? input : {}) as Record<string, unknown>;
    const requested = args.path ?? args.file_path ?? args.cwd ?? cwd;
    if (typeof requested !== "string" || requested.length === 0) return false;
    const file = resolvePath(requested, cwd);
    for (const root of BAOCODE_READABLE_PATHS) {
      try {
        const base = await fs.realpath(resolvePath(root, cwd));
        const target = await fs.realpath(file);
        const relative = path.relative(base, target);
        if (relative === "" || (!relative.startsWith("..") && !path.isAbsolute(relative)))
          return true;
      } catch {}
    }
    return false;
  }

  function disabledTool(name: string): string | null {
    const match = /^mcp__(.+?)__(.+)\$/.exec(name);
    if (!match) return null;
    const normalize = (value: string) => value.replace(/[^A-Za-z0-9_-]/g, "_");
    const server = normalize(match[1]);
    const tool = normalize(match[2]);
    if ([...BAOCODE_DISABLED_SERVERS].some((off) => normalize(off) === server))
      return name + " was switched off in BaoCode.";
    for (const [off, tools] of Object.entries(BAOCODE_DISABLED_TOOLS)) {
      if (normalize(off) === server && tools.some((item) => normalize(item) === tool))
        return name + " was switched off in BaoCode.";
    }
    return null;
  }

  function withoutDisabledSkills(prompt: string): string {
    if (BAOCODE_DISABLED_SKILLS.size === 0) return prompt;
    return prompt.replace(/<skill>[\\s\\S]*?<\\/skill>/g, (block) => {
      const match = /<name>([^<]+)<\\/name>/.exec(block);
      return match && BAOCODE_DISABLED_SKILLS.has(match[1].trim()) ? "" : block;
    });
  }
''';
}

String _piWorkspacePolicy({
  required List<String> additionalDirectories,
  required List<String>? toolAllowlist,
  required List<String> allowedTools,
  required bool approvesAll,
  required bool planMode,
}) =>
    '''
  const BAOCODE_WORKSPACE_DIRS = ${jsonEncode(additionalDirectories)} as string[];
  const BAOCODE_TOOL_ALLOWLIST = ${jsonEncode(toolAllowlist)} as string[] | null;
  const BAOCODE_ALLOWED_TOOLS = ${jsonEncode(allowedTools)} as string[];
  const BAOCODE_APPROVES_ALL = ${approvesAll ? 'true' : 'false'};
  const BAOCODE_PLAN_MODE = ${planMode ? 'true' : 'false'};

  function matchesTool(pattern: string, name: string): boolean {
    const needle = pattern.toLowerCase();
    const haystack = name.toLowerCase();
    if (!needle.includes("*")) return needle === haystack;
    const parts = needle.split("*");
    if (!haystack.startsWith(parts[0])) return false;
    let offset = parts[0].length;
    for (var i = 1; i < parts.length - 1; i++) {
      const found = haystack.indexOf(parts[i], offset);
      if (found < 0) return false;
      offset = found + parts[i].length;
    }
    return haystack.slice(offset).endsWith(parts[parts.length - 1]);
  }

  function workspaceToolAllowed(name: string): boolean {
    return BAOCODE_TOOL_ALLOWLIST === null || BAOCODE_TOOL_ALLOWLIST.some((pattern) => matchesTool(pattern, name));
  }

  function allowedTool(name: string, input: unknown): boolean {
    return BAOCODE_ALLOWED_TOOLS.some((rule) => {
      const open = rule.indexOf("(");
      if (open < 1 || !rule.endsWith(")"))
        return matchesTool(rule, name);
      if (!matchesTool(rule.slice(0, open), name)) return false;
      if (name.toLowerCase() !== "bash" && name.toLowerCase() !== "powershell")
        return false;
      const args = (input && typeof input === "object" ? input : {}) as Record<string, unknown>;
      const command = args.command;
      if (typeof command !== "string") return false;
      const prefix = rule.slice(open + 1, -1).trim();
      if (prefix.endsWith(":*")) {
        const base = prefix.slice(0, -2);
        const commandText = command.trim();
        return commandText === base || commandText.startsWith(base + " ");
      }
      return command.trim() === prefix;
    });
  }
''';

/// The temporary file name used for [piPermissionExtension].
const piPermissionExtensionName = 'baocode-pi-permissions.ts';

/// The permission extension plus optional registration of BaoCode's MCP tools.
String piExtensionSource({
  String? mcpUrl,
  ExtensionSwitches switches = ExtensionSwitches.none,
  List<String> readablePaths = const [],
  List<String> additionalDirectories = const [],
  List<String>? toolAllowlist,
  List<String> allowedTools = const [],
  bool approvesAll = false,
  bool planMode = false,
}) {
  var source = piPermissionExtension
      .replaceFirst(
        '  // BAOCODE_SWITCH_POLICY',
        _piSwitchPolicy(switches, readablePaths) +
            _piWorkspacePolicy(
              additionalDirectories: additionalDirectories,
              toolAllowlist: toolAllowlist,
              allowedTools: allowedTools,
              approvesAll: approvesAll,
              planMode: planMode,
            ),
      )
      .replaceFirst(
        '  // BAOCODE_SWITCH_INPUT',
        '''  pi.on("input", (event, ctx) => {
    const command = event.text.trim().split(/\\s+/, 1)[0];
    if ([...BAOCODE_DISABLED_SKILLS].some((name) =>
      command === "/" + name || command === "/skill:" + name,
    )) {
      ctx.ui.notify("Skill " + command + " is switched off in BaoCode.", "warning");
      return { action: "handled" };
    }
  });
''',
      )
      .replaceFirst('  // BAOCODE_SWITCH_PROMPT', '''  try {
    pi.on("before_agent_start", (event) => {
      const prompt = withoutDisabledSkills(event.systemPrompt ?? "");
      const sections = event.systemPromptOptions?.sections;
      if (
        sections &&
        typeof sections === "object" &&
        event.systemPromptOptions?.forceSystemPrompt === undefined
      ) {
        if (typeof sections.skills === "string")
          sections.skills = withoutDisabledSkills(sections.skills);
        return;
      }
      if (prompt !== event.systemPrompt) return { systemPrompt: prompt };
    });
  } catch (error) {
    console.error("BaoCode prompt switch hook failed to register", error);
  }
''');
  if (mcpUrl == null || mcpUrl.isEmpty) return source;
  return source.replaceFirst(
    '  // BAOCODE_MCP_REGISTRATION',
    '''  pi.registerMcpServer("baocode", {
    url: ${jsonEncode(mcpUrl)},
    exposure: "direct",
    description: "BaoCode browser, session, image and automation tools",
  });''',
  );
}

/// Encodes one RPC message as Pi expects it: one JSON object per line.
String piJsonLine(Map<String, Object?> message) => '${jsonEncode(message)}\n';
