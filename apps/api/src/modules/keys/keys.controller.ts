import type { FastifyReply, FastifyRequest } from "fastify";
import { Controller, GET, POST, PUT } from "fastify-decorators";

import { keyProofHeader } from "../../hooks/key-proof.hook.js";
import { requireUser } from "../../hooks/require-user.js";
import { STATE_MACHINE_LIMIT } from "../../infra/rate-limits.js";
import { idParams } from "../../infra/zod.js";
import {
  approveBody,
  createPairingBody,
  pairingListQuery,
  putBundleBody,
  putDeviceBody,
  putRecoveryBody,
  respondBody,
  revealBody,
} from "./keys.schemas.js";
import { KeysService } from "./keys.service.js";
import { PairingService } from "./pairing.service.js";

const pairingStep = { config: { rateLimit: STATE_MACHINE_LIMIT } };

/** Key material and device pairing (docs/E2E.md §4–§5, §12.1–12.2). */
@Controller("/api/keys")
export default class KeysController {
  @GET("/bundle")
  async bundle(req: FastifyRequest) {
    return KeysService.getBundle(requireUser(req).id);
  }

  /** ✱ First setup: the proof is checked against the hash in the body. */
  @PUT("/bundle")
  async putBundle(req: FastifyRequest, reply: FastifyReply) {
    const user = requireUser(req);
    const body = putBundleBody.parse(req.body);
    reply
      .status(201)
      .send(await KeysService.putBundle(user, keyProofHeader(req), body));
  }

  @GET("/device")
  async device(req: FastifyRequest) {
    return KeysService.getDevice(requireUser(req));
  }

  @PUT("/device", { config: { keyProof: true } })
  async putDevice(req: FastifyRequest) {
    const user = requireUser(req);
    return KeysService.putDevice(user, putDeviceBody.parse(req.body));
  }

  @PUT("/recovery", { config: { keyProof: true } })
  async putRecovery(req: FastifyRequest, reply: FastifyReply) {
    const user = requireUser(req);
    const { recoveryWrap } = putRecoveryBody.parse(req.body);
    await KeysService.putRecovery(user.id, recoveryWrap);
    reply.status(204).send();
  }

  @POST("/pairing", pairingStep)
  async createPairing(req: FastifyRequest, reply: FastifyReply) {
    const user = requireUser(req);
    const body = createPairingBody.parse(req.body);
    reply.status(201).send(await PairingService.create(user, body));
  }

  @GET("/pairing")
  async listPairing(req: FastifyRequest) {
    const user = requireUser(req);
    pairingListQuery.parse(req.query ?? {});
    return { items: await PairingService.listOpen(user.id) };
  }

  @GET("/pairing/:id")
  async pairing(req: FastifyRequest) {
    const user = requireUser(req);
    const { id } = idParams.parse(req.params);
    return PairingService.get(user.id, id);
  }

  @POST("/pairing/:id/respond", pairingStep)
  async respond(req: FastifyRequest) {
    const user = requireUser(req);
    const { id } = idParams.parse(req.params);
    const { approverPublicKey } = respondBody.parse(req.body);
    return PairingService.respond(user, id, approverPublicKey);
  }

  @POST("/pairing/:id/reveal", pairingStep)
  async reveal(req: FastifyRequest) {
    const user = requireUser(req);
    const { id } = idParams.parse(req.params);
    const { nonce } = revealBody.parse(req.body);
    return PairingService.reveal(user, id, nonce);
  }

  @POST("/pairing/:id/approve", {
    config: { keyProof: true, rateLimit: STATE_MACHINE_LIMIT },
  })
  async approve(req: FastifyRequest) {
    const user = requireUser(req);
    const { id } = idParams.parse(req.params);
    const { wrap } = approveBody.parse(req.body);
    return PairingService.approve(user, id, wrap);
  }

  @POST("/pairing/:id/deny", pairingStep)
  async deny(req: FastifyRequest) {
    const user = requireUser(req);
    const { id } = idParams.parse(req.params);
    return PairingService.deny(user.id, id);
  }
}
