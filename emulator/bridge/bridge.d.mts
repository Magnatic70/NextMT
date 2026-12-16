/** the sync5 companion bridge's typed surface (bridge.mjs is plain ESM) */
export function startBridge(opts?: {
  wsPort?: number;
  host?: string;
  port?: number;
}): { close(): void; wsPort: number };
