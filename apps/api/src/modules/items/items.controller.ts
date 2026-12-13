import {
  batchRequestSchema,
  changesQuerySchema,
  deleteItemRequestSchema,
  itemIdSchema,
  putItemRequestSchema,
} from "@termio/common";
import type { FastifyRequest } from "fastify";
import { Controller, DELETE, GET, POST, PUT } from "fastify-decorators";
import { z } from "zod";

import { requireUser } from "../../hooks/require-user.js";
import { idParams, objectId } from "../../infra/zod.js";
import { ItemsService } from "./items.service.js";

/** 500 ops × 64 KiB blobs, base64url-encoded, plus JSON overhead. */
export const BATCH_BODY_LIMIT = 48 * 1024 * 1024;

const itemParams = z.object({ id: objectId, itemId: itemIdSchema });

/** Sealed items and the changes feed (docs/E2E.md §8, §12.5). */
@Controller("/api/vaults")
export default class ItemsController {
  @GET("/:id/changes")
  async changes(req: FastifyRequest) {
    const user = requireUser(req);
    const { id } = idParams.parse(req.params);
    const { cursor, limit } = changesQuerySchema.parse(req.query ?? {});
    return ItemsService.changes(user.id, id, cursor, limit);
  }

  @PUT("/:id/items/:itemId")
  async put(req: FastifyRequest) {
    const user = requireUser(req);
    const { id, itemId } = itemParams.parse(req.params);
    return ItemsService.put(
      user.id,
      id,
      itemId,
      putItemRequestSchema.parse(req.body),
    );
  }

  @DELETE("/:id/items/:itemId")
  async remove(req: FastifyRequest) {
    const user = requireUser(req);
    const { id, itemId } = itemParams.parse(req.params);
    const { baseRev } = deleteItemRequestSchema.parse(req.body);
    return ItemsService.remove(user.id, id, itemId, baseRev);
  }

  @POST("/:id/items/batch", { bodyLimit: BATCH_BODY_LIMIT })
  async batch(req: FastifyRequest) {
    const user = requireUser(req);
    const { id } = idParams.parse(req.params);
    return ItemsService.batch(user.id, id, batchRequestSchema.parse(req.body));
  }
}
