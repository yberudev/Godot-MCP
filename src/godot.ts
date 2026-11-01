import { readdirSync, readFileSync, unlinkSync, existsSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import WebSocket from "ws";

export interface Instance {
  port: number;
  token: string;
  pid: number;
  project_path: string;
  project_name: string;
  godot_version: string;
  executable: string;
}

const INSTANCE_DIR = join(homedir(), ".godot_mega_mcp", "instances");

function pidAlive(pid: number): boolean {
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
}

/** Editors that have the addon enabled, found via the per-instance info files. */
export function discoverInstances(): Instance[] {
  if (!existsSync(INSTANCE_DIR)) return [];
  const out: Instance[] = [];
  for (const f of readdirSync(INSTANCE_DIR)) {
    if (!f.endsWith(".json")) continue;
    const full = join(INSTANCE_DIR, f);
    try {
      const inst = JSON.parse(readFileSync(full, "utf8")) as Instance;
      if (pidAlive(inst.pid)) out.push(inst);
      else unlinkSync(full);
    } catch {
      /* unreadable or racing with the editor; ignore */
    }
  }
  return out;
}

export class GodotError extends Error {}

export class GodotConnection {
  private ws: WebSocket | null = null;
  private pending = new Map<number, { resolve: (v: unknown) => void; reject: (e: Error) => void; timer: NodeJS.Timeout }>();
  private nextId = 1;
  current: Instance | null = null;
  /** Explicit choice from godot_select; otherwise picked automatically. */
  preferredPort: number | null = process.env.GODOT_MCP_PORT ? Number(process.env.GODOT_MCP_PORT) : null;

  private pick(instances: Instance[]): Instance {
    if (instances.length === 0) {
      throw new GodotError(
        "No Godot editor with the Mega MCP addon is running. Open a project in Godot with the addon enabled " +
          "(use addon_install, then cli_open_editor), or use the cli_* tools which work without the editor.",
      );
    }
    if (this.preferredPort) {
      const m = instances.find((i) => i.port === this.preferredPort);
      if (m) return m;
    }
    if (instances.length === 1) return instances[0];
    const cwd = process.cwd();
    const byCwd = instances.find((i) => cwd.startsWith(i.project_path.replace(/\/$/, "")));
    if (byCwd) return byCwd;
    throw new GodotError(
      "Several Godot editors are running; call godot_select with one of these ports: " +
        instances.map((i) => `${i.port} (${i.project_name || i.project_path})`).join(", "),
    );
  }

  private async open(inst: Instance): Promise<void> {
    await new Promise<void>((resolve, reject) => {
      const ws = new WebSocket(`ws://127.0.0.1:${inst.port}`, { maxPayload: 64 * 1024 * 1024 });
      const fail = (e: Error) => reject(new GodotError(`Cannot connect to Godot on port ${inst.port}: ${e.message}`));
      ws.once("error", fail);
      ws.once("open", () => {
        ws.removeListener("error", fail);
        this.ws = ws;
        this.current = inst;
        ws.on("message", (data) => this.onMessage(data.toString()));
        ws.on("close", () => this.onClose(ws));
        ws.on("error", () => undefined);
        this.send("auth", { token: inst.token }, 5000).then(() => resolve(), reject);
      });
    });
  }

  private onClose(ws: WebSocket) {
    if (this.ws !== ws) return;
    this.ws = null;
    for (const [id, p] of this.pending) {
      clearTimeout(p.timer);
      p.reject(new GodotError("Connection to Godot closed"));
      this.pending.delete(id);
    }
  }

  private onMessage(text: string) {
    let msg: { id: number; result?: unknown; error?: string };
    try {
      msg = JSON.parse(text);
    } catch {
      return;
    }
    const p = this.pending.get(msg.id);
    if (!p) return;
    clearTimeout(p.timer);
    this.pending.delete(msg.id);
    if (msg.error !== undefined) p.reject(new GodotError(msg.error));
    else p.resolve(msg.result);
  }

  private send(method: string, params: unknown, timeoutMs: number): Promise<unknown> {
    return new Promise((resolve, reject) => {
      if (!this.ws || this.ws.readyState !== WebSocket.OPEN) {
        reject(new GodotError("Not connected to Godot"));
        return;
      }
      const id = this.nextId++;
      const timer = setTimeout(() => {
        this.pending.delete(id);
        reject(new GodotError(`Godot did not answer '${method}' within ${timeoutMs} ms`));
      }, timeoutMs);
      this.pending.set(id, { resolve, reject, timer });
      this.ws.send(JSON.stringify({ id, method, params }));
    });
  }

  async connect(): Promise<Instance> {
    if (this.ws && this.ws.readyState === WebSocket.OPEN && this.current) {
      if (pidAlive(this.current.pid)) return this.current;
      this.ws.terminate();
      this.ws = null;
    }
    await this.open(this.pick(discoverInstances()));
    return this.current!;
  }

  select(port: number) {
    this.preferredPort = port;
    this.ws?.close();
    this.ws = null;
  }

  async call(method: string, params: unknown = {}, timeoutMs = 30000): Promise<unknown> {
    await this.connect();
    return this.send(method, params, timeoutMs);
  }
}
