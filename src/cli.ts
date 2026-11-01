import { spawn } from "node:child_process";
import { cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
export const ADDON_SRC = resolve(here, "..", "addon", "godot_mega_mcp");

export function findGodot(hint?: string): string {
  const candidates = [
    process.env.GODOT_PATH,
    hint,
    "/Applications/Godot.app/Contents/MacOS/Godot",
    "/Applications/Godot_mono.app/Contents/MacOS/Godot",
    "/usr/bin/godot",
    "/usr/local/bin/godot",
    "/snap/bin/godot",
    "C:\\Program Files\\Godot\\Godot.exe",
  ].filter((c): c is string => !!c);
  for (const c of candidates) if (existsSync(c)) return c;
  return "godot"; // rely on PATH
}

export interface RunResult {
  exit_code: number | null;
  timed_out: boolean;
  output: string;
}

export function runGodot(args: string[], opts: { cwd?: string; timeoutMs?: number; godot?: string } = {}): Promise<RunResult> {
  return new Promise((res) => {
    const child = spawn(opts.godot ?? findGodot(), args, { cwd: opts.cwd, stdio: ["ignore", "pipe", "pipe"] });
    let out = "";
    const MAX = 400_000;
    const add = (d: Buffer) => {
      out += d.toString();
      if (out.length > MAX) out = out.slice(out.length - MAX);
    };
    child.stdout.on("data", add);
    child.stderr.on("data", add);
    let timedOut = false;
    const timer = setTimeout(() => {
      timedOut = true;
      child.kill("SIGKILL");
    }, opts.timeoutMs ?? 60_000);
    child.on("error", (e) => {
      clearTimeout(timer);
      res({ exit_code: null, timed_out: false, output: `Failed to start Godot: ${e.message}` });
    });
    child.on("close", (code) => {
      clearTimeout(timer);
      res({ exit_code: code, timed_out: timedOut, output: out.replace(/\x1b\[[0-9;]*m/g, "") });
    });
  });
}

/** Keep a Godot log readable: filter by regex, errors only, and cap the number of lines (the tail wins). */
export function filterOutput(output: string, o: { grep?: string; errors_only?: boolean; tail?: number } = {}): string {
  let lines = output.split("\n");
  if (o.errors_only) lines = lines.filter((l) => /(ERROR|SCRIPT ERROR|Parse Error|WARNING|Failed|Invalid)/i.test(l));
  if (o.grep) {
    const re = new RegExp(o.grep, "i");
    lines = lines.filter((l) => re.test(l));
  }
  const cap = o.tail ?? 200;
  const dropped = lines.length > cap ? lines.length - cap : 0;
  if (dropped) lines = lines.slice(-cap);
  return (dropped ? `[... ${dropped} earlier lines omitted; use grep/tail to narrow]\n` : "") + lines.join("\n");
}

/** The import log is tens of KB of progress lines; reduce it to what matters. */
export function summarizeImport(r: RunResult): Record<string, unknown> {
  const lines = r.output.split("\n");
  const reimported = new Set(lines.filter((l) => /\] reimport \| [^ ]/.test(l) && !/Preparando|Preparing|Executando|Finalizando/i.test(l)).map((l) => l.split("| ")[1]?.trim()));
  const problems = lines.filter((l) => /(ERROR|SCRIPT ERROR|Parse Error|WARNING)/i.test(l));
  return { exit_code: r.exit_code, timed_out: r.timed_out, reimported_files: reimported.size, problems: problems.slice(0, 40), tail: lines.filter((l) => l.trim()).slice(-6) };
}

export function launchEditor(projectPath: string, godot = findGodot()): number | undefined {
  const child = spawn(godot, ["--editor", "--path", projectPath], { detached: true, stdio: "ignore" });
  child.unref();
  return child.pid;
}

/** Copy the addon into <project>/addons and enable it in project.godot. */
export function installAddon(projectPath: string): { installed: string; enabled: boolean } {
  const pj = join(projectPath, "project.godot");
  if (!existsSync(pj)) throw new Error(`No project.godot in ${projectPath}`);
  const dest = join(projectPath, "addons", "godot_mega_mcp");
  mkdirSync(dirname(dest), { recursive: true });
  cpSync(ADDON_SRC, dest, { recursive: true });

  const entry = "res://addons/godot_mega_mcp/plugin.cfg";
  let text = readFileSync(pj, "utf8");
  if (text.includes(entry)) return { installed: dest, enabled: true };
  const m = text.match(/^enabled=PackedStringArray\((.*)\)\s*$/m);
  if (m && /\[editor_plugins\]/.test(text)) {
    const inner = m[1].trim();
    const merged = inner ? `${inner}, "${entry}"` : `"${entry}"`;
    text = text.replace(m[0], `enabled=PackedStringArray(${merged})`);
  } else if (/\[editor_plugins\]/.test(text)) {
    text = text.replace(/\[editor_plugins\]\s*\n/, `[editor_plugins]\n\nenabled=PackedStringArray("${entry}")\n`);
  } else {
    text = text.replace(/\s*$/, "\n") + `\n[editor_plugins]\n\nenabled=PackedStringArray("${entry}")\n`;
  }
  writeFileSync(pj, text);
  return { installed: dest, enabled: true };
}

export function scaffoldProject(path: string, name: string, opts: { renderer?: string; width?: number; height?: number }): string {
  mkdirSync(path, { recursive: true });
  const pj = join(path, "project.godot");
  if (existsSync(pj)) throw new Error(`${pj} already exists`);
  const renderer = opts.renderer ?? "forward_plus";
  const features = `"4.${process.env.GODOT_MINOR ?? "4"}"`;
  writeFileSync(
    pj,
    `; Engine configuration file.
config_version=5

[application]

config/name="${name.replace(/"/g, "")}"
config/features=PackedStringArray(${features}, "${renderer === "gl_compatibility" ? "GL Compatibility" : renderer === "mobile" ? "Mobile" : "Forward Plus"}")

[display]

window/size/viewport_width=${opts.width ?? 1152}
window/size/viewport_height=${opts.height ?? 648}

[rendering]

renderer/rendering_method="${renderer}"
`,
  );
  writeFileSync(join(path, ".gitignore"), ".godot/\n*.translation\n");
  return pj;
}

/**
 * Run the real game window with Movie Maker and return frames as PNG base64.
 * `at` picks which frame numbers to return (default: the last one). User args go after `--`, after the scene.
 */
export async function captureFrames(
  projectPath: string,
  opts: { scene?: string; frames: number; fps: number; width?: number; height?: number; args?: string[]; at?: number[] },
): Promise<{ images_base64: string[]; picked: number[]; output: string }> {
  const dir = mkdtempSync(join(tmpdir(), "godot-mcp-capture-"));
  try {
    const args = ["--path", projectPath, "--write-movie", join(dir, "frame.png"), "--fixed-fps", String(opts.fps), "--quit-after", String(opts.frames)];
    if (opts.width && opts.height) args.push("--resolution", `${opts.width}x${opts.height}`);
    if (opts.scene) args.push(opts.scene);
    if (opts.args && opts.args.length) args.push("--", ...opts.args);
    const r = await runGodot(args, { timeoutMs: Math.max(120_000, opts.frames * 400) });
    const files = readdirSync(dir).filter((f) => f.endsWith(".png")).sort();
    const wanted = (opts.at && opts.at.length ? opts.at : [files.length - 1]).map((i) => Math.min(Math.max(0, i), files.length - 1)).slice(0, 8);
    const images = files.length ? wanted.map((i) => readFileSync(join(dir, files[i])).toString("base64")) : [];
    return { images_base64: images, picked: wanted, output: filterOutput(r.output, { errors_only: true, tail: 40 }) };
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}
