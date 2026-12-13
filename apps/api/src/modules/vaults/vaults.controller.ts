import {
  createVaultRequestSchema,
  grantMemberRequestSchema,
  putOwnerPinRequestSchema,
  rotateVaultRequestSchema,
  updateMemberRequestSchema,
  updateVaultRequestSchema,
} from "@termio/common";
import type { FastifyReply, FastifyRequest } from "fastify";
import { Controller, DELETE, GET, PATCH, POST, PUT } from "fastify-decorators";
import { z } from "zod";

import { requireUser } from "../../hooks/require-user.js";
import { STATE_MACHINE_LIMIT } from "../../infra/rate-limits.js";
import { idParams, objectId } from "../../infra/zod.js";
import { MembersService } from "./members.service.js";
import { RotationService } from "./rotation.service.js";
import { VaultsService } from "./vaults.service.js";

/** Rotation re-sends every live item (≤ 10,000 × 64 KiB in theory). */
export const ROTATE_BODY_LIMIT = 128 * 1024 * 1024;

const memberParams = z.object({
  id: objectId,
  userId: z.union([z.literal("me"), objectId]),
});
const userParams = z.object({ id: objectId, userId: objectId });

/** Vaults and members (docs/E2E.md §6, §9, §12.3). */
@Controller("/api/vaults")
export default class VaultsController {
  @GET("")
  async list(req: FastifyRequest) {
    return VaultsService.list(requireUser(req).id);
  }

  @POST("", { config: { keyProof: true } })
  async create(req: FastifyRequest, reply: FastifyReply) {
    const user = requireUser(req);
    const body = createVaultRequestSchema.parse(req.body);
    reply.status(201).send(await VaultsService.create(user.id, body));
  }

  @GET("/:id")
  async get(req: FastifyRequest) {
    const user = requireUser(req);
    const { id } = idParams.parse(req.params);
    return VaultsService.get(user.id, id);
  }

  @PATCH("/:id")
  async rename(req: FastifyRequest) {
    const user = requireUser(req);
    const { id } = idParams.parse(req.params);
    const { name } = updateVaultRequestSchema.parse(req.body);
    return VaultsService.rename(user.id, id, name);
  }

  @DELETE("/:id", { config: { keyProof: true } })
  async remove(req: FastifyRequest, reply: FastifyReply) {
    const user = requireUser(req);
    const { id } = idParams.parse(req.params);
    await VaultsService.remove(user.id, id);
    reply.status(204).send();
  }

  @GET("/:id/members")
  async members(req: FastifyRequest) {
    const user = requireUser(req);
    const { id } = idParams.parse(req.params);
    return MembersService.list(user.id, id);
  }

  @PUT("/:id/members/me/pin", { config: { keyProof: true } })
  async pin(req: FastifyRequest) {
    const user = requireUser(req);
    const { id } = idParams.parse(req.params);
    const { ownerPin } = putOwnerPinRequestSchema.parse(req.body);
    return MembersService.putOwnerPin(user.id, id, ownerPin);
  }

  @POST("/:id/members/:userId/grant", {
    config: { keyProof: true, rateLimit: STATE_MACHINE_LIMIT },
  })
  async grant(req: FastifyRequest) {
    const user = requireUser(req);
    const { id, userId } = userParams.parse(req.params);
    const body = grantMemberRequestSchema.parse(req.body);
    return MembersService.grant(user.id, id, userId, body);
  }

  @PATCH("/:id/members/:userId")
  async updateMember(req: FastifyRequest) {
    const user = requireUser(req);
    const { id, userId } = userParams.parse(req.params);
    const { role } = updateMemberRequestSchema.parse(req.body);
    return MembersService.updateRole(user.id, id, userId, role);
  }

  /** Owner removes `:userId`, or a member leaves with `me`. */
  @DELETE("/:id/members/:userId")
  async removeMember(req: FastifyRequest, reply: FastifyReply) {
    const user = requireUser(req);
    const { id, userId } = memberParams.parse(req.params);
    await MembersService.remove(user.id, id, userId);
    reply.status(204).send();
  }

  @POST("/:id/rotate", {
    bodyLimit: ROTATE_BODY_LIMIT,
    config: { keyProof: true },
  })
  async rotate(req: FastifyRequest) {
    const user = requireUser(req);
    const { id } = idParams.parse(req.params);
    const body = rotateVaultRequestSchema.parse(req.body);
    return RotationService.rotate(user.id, id, body);
  }
}
