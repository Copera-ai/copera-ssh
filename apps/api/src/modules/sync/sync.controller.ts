import type { OutgoingHttpHeaders } from "node:http";

import type { FastifyReply, FastifyRequest } from "fastify";
import { Controller, GET } from "fastify-decorators";
import { Types } from "mongoose";

import { requireUser } from "../../hooks/require-user.js";
import { Events, type SyncEnvelope } from "../../infra/events.js";
import { Session } from "../../models/Session.model.js";
import { Vault } from "../../models/Vault.model.js";
import { VaultMember } from "../../models/VaultMember.model.js";

export const PING_INTERVAL_MS = 25_000;

export function formatEvent(event: SyncEnvelope): string {
  return `event: ${event.name}\ndata: ${JSON.stringify(event.data)}\n\n`;
}

@Controller("/api/sync")
export default class SyncController {
  /**
   * Server-Sent Events: `vault`, `membership`, `invite`, `pairing`
   * (docs/api.md), a `vault` event per vault on connect, and a `: ping`
   * comment every 25 s.
   */
  @GET("/events")
  async events(req: FastifyRequest, reply: FastifyReply) {
    const user = requireUser(req);
    reply.hijack();
    const res = reply.raw;
    res.writeHead(200, {
      // Hijacked replies skip Fastify's headers; keep the CORS ones.
      ...(reply.getHeaders() as OutgoingHttpHeaders),
      "Content-Type": "text/event-stream; charset=utf-8",
      "Cache-Control": "no-cache, no-transform",
      Connection: "keep-alive",
      "X-Accel-Buffering": "no",
    });
    res.write("retry: 3000\n\n");

    const send = (event: SyncEnvelope) => {
      if (!res.writableEnded) res.write(formatEvent(event));
    };
    // Subscribe before reading the snapshot so no change falls in between.
    const unsubscribe = Events.subscribe(user.id, send);
    // A revoked session (logout, device removal, password change, token
    // reuse) ends its stream at once; the ping re-checks it as a backstop.
    const end = () => {
      if (!res.writableEnded) res.end();
    };
    const stopRevoked = Events.onSessionRevoked(user.sessionId, end);
    const ping = setInterval(() => {
      if (res.writableEnded) return;
      Session.exists({
        _id: new Types.ObjectId(user.sessionId),
        revokedAt: null,
        expiresAt: { $gt: new Date() },
      })
        .then((live) => (live ? res.write(": ping\n\n") : end()))
        .catch(() => undefined);
    }, PING_INTERVAL_MS);
    res.on("close", () => {
      clearInterval(ping);
      unsubscribe();
      stopRevoked();
    });

    try {
      const members = await VaultMember.find(
        { userId: new Types.ObjectId(user.id) },
        { vaultId: 1 },
      ).lean();
      const vaults = await Vault.find(
        { _id: { $in: members.map((m) => m.vaultId) } },
        { changeSeq: 1 },
      ).lean();
      for (const vault of vaults) {
        send({
          name: "vault",
          data: { vaultId: vault._id.toString(), changeSeq: vault.changeSeq },
        });
      }
    } catch (error) {
      req.log.error({ err: error }, "SSE snapshot failed");
      res.end();
    }
  }
}
