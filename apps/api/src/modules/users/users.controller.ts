import { updateMeRequestSchema } from "@termio/common";
import type { FastifyRequest } from "fastify";
import { Controller, GET, PATCH } from "fastify-decorators";

import { requireUser } from "../../hooks/require-user.js";
import { idParams } from "../../infra/zod.js";
import { KeysService } from "../keys/keys.service.js";
import { UsersService } from "./users.service.js";

@Controller("/api")
export default class UsersController {
  @GET("/me")
  async me(req: FastifyRequest) {
    return UsersService.getMe(requireUser(req).id);
  }

  @PATCH("/me")
  async updateMe(req: FastifyRequest) {
    const user = requireUser(req);
    return UsersService.updateMe(
      user.id,
      updateMeRequestSchema.parse(req.body),
    );
  }

  /** Identity key of a co-member or invitation counterpart (docs/E2E.md §12.1). */
  @GET("/users/:id/identity")
  async identity(req: FastifyRequest) {
    const user = requireUser(req);
    const { id } = idParams.parse(req.params);
    return KeysService.getIdentity(user.id, id);
  }
}
