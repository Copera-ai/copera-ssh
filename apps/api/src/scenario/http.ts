/**
 * HTTP, SSE and fake-crypto helpers for the scenario (node: built-ins only,
 * so Node runs these files directly with type stripping).
 */
import { createECDH, createHash, randomBytes } from "node:crypto";

export type Json = Record<string, unknown>;
export interface Reply {
  status: number;
  body: Json;
}

export const b64 = (bytes: Uint8Array) =>
  Buffer.from(bytes).toString("base64url");
export const sha256 = (...parts: Uint8Array[]) => {
  const hash = createHash("sha256");
  for (const part of parts) hash.update(part);
  return hash.digest();
};
export const label = (name: string) => Buffer.from(`termio/v1/${name}`, "utf8");
export const sleep = (ms: number) =>
  new Promise((resolve) => setTimeout(resolve, ms));

export function publicKey(): string {
  const ecdh = createECDH("prime256v1");
  ecdh.generateKeys();
  return b64(ecdh.getPublicKey(undefined, "uncompressed"));
}

export function sealed(size: number): string {
  const bytes = randomBytes(size);
  bytes[0] = 0x01;
  return b64(bytes);
}

/** A fake item blob: 29 + 64·k bytes, format 0x01, random content. */
export const itemBlob = (blocks = 1) => sealed(29 + 64 * blocks);
export const itemId = () => b64(randomBytes(16));
export const objectId = () => randomBytes(12).toString("hex");

// No parameter properties: Node's type stripping runs this file directly.
export class Check {
  private readonly log: (line: string) => void;
  constructor(log: (line: string) => void) {
    this.log = log;
  }
  step(name: string): void {
    this.log(`• ${name}`);
  }
  status(reply: Reply, expected: number, what: string, code?: string): Json {
    if (reply.status !== expected || (code && reply.body.code !== code)) {
      throw new Error(
        `${what}: expected ${expected}${code ? ` ${code}` : ""}, got ${reply.status} ${JSON.stringify(reply.body)}`,
      );
    }
    return reply.body;
  }
  that(condition: boolean, what: string): void {
    if (!condition) throw new Error(`Assertion failed: ${what}`);
  }
}

export function client(baseUrl: string) {
  return async function call(
    method: string,
    path: string,
    options: { token?: string; proof?: string; body?: unknown } = {},
  ): Promise<Reply> {
    const headers: Record<string, string> = {};
    if (options.token) headers.authorization = `Bearer ${options.token}`;
    if (options.proof) headers["x-key-proof"] = options.proof;
    if (options.body !== undefined)
      headers["content-type"] = "application/json";
    const res = await fetch(`${baseUrl}/api${path}`, {
      method,
      headers,
      body:
        options.body === undefined ? undefined : JSON.stringify(options.body),
    });
    const text = await res.text();
    return { status: res.status, body: text ? (JSON.parse(text) as Json) : {} };
  };
}

/** Collects SSE events from `/sync/events` until `close()`. */
export function openEvents(baseUrl: string, token: string) {
  const events: { name: string; data: Record<string, unknown> }[] = [];
  const controller = new AbortController();
  const ready = (async () => {
    const res = await fetch(`${baseUrl}/api/sync/events`, {
      headers: { authorization: `Bearer ${token}` },
      signal: controller.signal,
    });
    if (res.status !== 200 || !res.body)
      throw new Error(`SSE status ${res.status}`);
    return res.body;
  })();
  const pump = ready
    .then(async (body) => {
      const decoder = new TextDecoder();
      let buffer = "";
      for await (const chunk of body) {
        buffer += decoder.decode(chunk as Uint8Array, { stream: true });
        let cut = buffer.indexOf("\n\n");
        while (cut >= 0) {
          const block = buffer.slice(0, cut);
          buffer = buffer.slice(cut + 2);
          const name = /^event: (.+)$/m.exec(block)?.[1];
          const data = /^data: (.+)$/m.exec(block)?.[1];
          if (name && data) events.push({ name, data: JSON.parse(data) });
          cut = buffer.indexOf("\n\n");
        }
      }
    })
    .catch(() => undefined);
  return {
    events,
    ready,
    async waitFor(
      pred: (e: { name: string; data: Json }) => boolean,
      ms = 3000,
    ) {
      const until = Date.now() + ms;
      while (Date.now() < until) {
        const hit = events.find(pred);
        if (hit) return hit;
        await sleep(25);
      }
      throw new Error("SSE event not received");
    },
    async close() {
      controller.abort();
      await pump;
    },
  };
}

export type Api = ReturnType<typeof client>;
export type EventStream = ReturnType<typeof openEvents>;

export interface Actor {
  id: string;
  email: string;
  token: string;
  refreshToken: string;
  deviceId: string;
}

export interface ActorKeys {
  proof: string;
  identityPublicKey: string;
}
