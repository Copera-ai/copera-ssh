import cors from "@fastify/cors";
import rateLimit from "@fastify/rate-limit";
import Fastify, {
  type FastifyBaseLogger,
  type FastifyInstance,
  LogController,
} from "fastify";
import { bootstrap } from "fastify-decorators";

import { authHook } from "../hooks/auth.hook.js";
import { errorHandler, notFoundHandler } from "../hooks/error-handler.js";
import { keyProofHook } from "../hooks/key-proof.hook.js";
import AuthController from "../modules/auth/auth.controller.js";
import DevicesController from "../modules/devices/devices.controller.js";
import HealthController from "../modules/health/health.controller.js";
import InvitesController from "../modules/invites/invites.controller.js";
import ItemsController from "../modules/items/items.controller.js";
import KeysController from "../modules/keys/keys.controller.js";
import SyncController from "../modules/sync/sync.controller.js";
import UsersController from "../modules/users/users.controller.js";
import VaultsController from "../modules/vaults/vaults.controller.js";
import { trustProxySetting } from "./client-ip.js";
import { Env } from "./env.js";
import { rootLogger } from "./logger.js";

const JSON_BODY_LIMIT = 1024 * 1024;

function corsOrigins(): "*" | string[] {
  const list = Env.CORS_ORIGIN.split(",")
    .map((origin) => origin.trim().replace(/\/+$/, ""))
    .filter(Boolean);
  return list.length === 0 || list.includes("*") ? "*" : list;
}

export async function buildServer(): Promise<FastifyInstance> {
  const server = Fastify({
    loggerInstance: rootLogger as FastifyBaseLogger,
    // Our own onResponse line replaces Fastify's request logs.
    logController: new LogController({ disableRequestLogging: true }),
    bodyLimit: JSON_BODY_LIMIT,
    trustProxy: trustProxySetting(Env.TRUST_PROXY),
    routerOptions: { ignoreTrailingSlash: true },
  });

  // One line per request. Path only, never the query string.
  server.addHook("onResponse", (request, reply, done) => {
    request.log.info(
      `${Math.round(reply.elapsedTime)}ms ${request.method} ${request.url.split("?")[0]} ${reply.statusCode}`,
    );
    done();
  });

  const origins = corsOrigins();
  await server.register(cors, {
    // Requests without Origin (the macOS app, curl) are not CORS requests.
    origin: (origin, callback) => {
      if (!origin || origins === "*") return callback(null, true);
      callback(null, origins.includes(origin));
    },
    methods: ["GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"],
    maxAge: 600,
  });

  // Only routes with `config.rateLimit` are limited. preHandler so the
  // parsed body (login email) is available to key generators.
  await server.register(rateLimit, { global: false, hook: "preHandler" });

  server.setErrorHandler(errorHandler);
  server.setNotFoundHandler(notFoundHandler);

  // Accept an empty body with `Content-Type: application/json`.
  server.removeContentTypeParser("application/json");
  server.addContentTypeParser(
    "application/json",
    { parseAs: "string" },
    (_request, body, done) => {
      const text = body as string;
      if (text.trim() === "") return done(null, undefined);
      try {
        done(null, JSON.parse(text));
      } catch {
        done(
          Object.assign(new Error("Body is not valid JSON"), {
            statusCode: 400,
          }),
          undefined,
        );
      }
    },
  );

  server.addHook("onRequest", authHook);
  // ✱ routes (config.keyProof): after auth, before the handler parses a body.
  server.addHook("preHandler", keyProofHook);

  // New controllers must be added to this explicit list.
  await server.register(bootstrap, {
    controllers: [
      HealthController,
      AuthController,
      UsersController,
      DevicesController,
      KeysController,
      VaultsController,
      InvitesController,
      ItemsController,
      SyncController,
    ],
  });

  await server.ready();
  return server;
}
