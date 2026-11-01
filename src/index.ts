#!/usr/bin/env node
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { GodotConnection } from "./godot.js";
import { buildTools, toContent } from "./tools.js";

const godot = new GodotConnection();
const server = new McpServer({ name: "godot-mega-mcp", version: "0.1.0" });

for (const tool of buildTools()) {
  server.registerTool(tool.name, { description: tool.description, inputSchema: tool.shape }, async (args) => {
    try {
      const result = await tool.handler((args ?? {}) as Record<string, unknown>, godot);
      return { content: toContent(result) };
    } catch (e) {
      return { isError: true, content: [{ type: "text" as const, text: (e as Error).message }] };
    }
  });
}

await server.connect(new StdioServerTransport());
