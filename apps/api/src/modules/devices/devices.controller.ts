import type { FastifyReply, FastifyRequest } from "fastify";
import { Controller, DELETE, GET, POST } from "fastify-decorators";

import { requireUser } from "../../hooks/require-user.js";
import { idParams } from "../../infra/zod.js";
import { DevicesService } from "./devices.service.js";

@Controller("/api/devices")
export default class DevicesController {
  @GET("")
  async list(req: FastifyRequest) {
    const user = requireUser(req);
    return DevicesService.list(user.id, user.deviceId);
  }

  @DELETE("/:id")
  async remove(req: FastifyRequest, reply: FastifyReply) {
    const user = requireUser(req);
    const { id } = idParams.parse(req.params);
    await DevicesService.removeDevice(user.id, id);
    return reply.status(204).send();
  }

  @POST("/sign-out-all")
  async signOutAll(req: FastifyRequest) {
    const user = requireUser(req);
    return {
      revoked: await DevicesService.signOutOthers(user.id, user.sessionId),
    };
  }
}
