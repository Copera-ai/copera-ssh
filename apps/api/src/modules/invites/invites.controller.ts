import type { FastifyReply, FastifyRequest } from "fastify";
import { Controller, GET, POST } from "fastify-decorators";

import { requireUser } from "../../hooks/require-user.js";
import { STATE_MACHINE_LIMIT } from "../../infra/rate-limits.js";
import { idParams } from "../../infra/zod.js";
import { acceptBody, createInviteBody, nonceBody } from "./invites.schemas.js";
import { InvitesService } from "./invites.service.js";

const limited = { config: { rateLimit: STATE_MACHINE_LIMIT } };

/** Invitations (docs/E2E.md §7, §12.4). */
@Controller("/api")
export default class InvitesController {
  @POST("/vaults/:id/invites", limited)
  async create(req: FastifyRequest, reply: FastifyReply) {
    const user = requireUser(req);
    const { id } = idParams.parse(req.params);
    const body = createInviteBody.parse(req.body);
    reply.status(201).send(await InvitesService.create(user.id, id, body));
  }

  @GET("/invites")
  async list(req: FastifyRequest) {
    return InvitesService.list(requireUser(req).id);
  }

  @GET("/invites/:id")
  async get(req: FastifyRequest) {
    const user = requireUser(req);
    const { id } = idParams.parse(req.params);
    return InvitesService.get(user.id, id);
  }

  @POST("/invites/:id/accept", limited)
  async accept(req: FastifyRequest) {
    const user = requireUser(req);
    const { id } = idParams.parse(req.params);
    const { commitment } = acceptBody.parse(req.body);
    return InvitesService.accept(user.id, id, commitment);
  }

  @POST("/invites/:id/respond", limited)
  async respond(req: FastifyRequest) {
    const user = requireUser(req);
    const { id } = idParams.parse(req.params);
    const { nonce } = nonceBody.parse(req.body);
    return InvitesService.respond(user.id, id, nonce);
  }

  @POST("/invites/:id/reveal", limited)
  async reveal(req: FastifyRequest) {
    const user = requireUser(req);
    const { id } = idParams.parse(req.params);
    const { nonce } = nonceBody.parse(req.body);
    return InvitesService.reveal(user.id, id, nonce);
  }

  @POST("/invites/:id/restart", limited)
  async restart(req: FastifyRequest) {
    const user = requireUser(req);
    const { id } = idParams.parse(req.params);
    return InvitesService.restart(user.id, id);
  }

  @POST("/invites/:id/decline", limited)
  async decline(req: FastifyRequest) {
    const user = requireUser(req);
    const { id } = idParams.parse(req.params);
    return InvitesService.decline(user.id, id);
  }

  @POST("/invites/:id/cancel", limited)
  async cancel(req: FastifyRequest) {
    const user = requireUser(req);
    const { id } = idParams.parse(req.params);
    return InvitesService.cancel(user.id, id);
  }
}
