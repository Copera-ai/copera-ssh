import "reflect-metadata";

import { Env } from "./infra/env.js";
import { createLogger } from "./infra/logger.js";
import { connectMongo, disconnectMongo } from "./infra/mongoose.js";
import { buildServer } from "./infra/server.js";

const log = createLogger("main");

await connectMongo();
const server = await buildServer();
await server.listen({ port: Env.PORT, host: "0.0.0.0" });

let stopping = false;
async function shutdown(signal: string): Promise<void> {
  if (stopping) return;
  stopping = true;
  log.info({ signal }, "Shutting down");
  await server.close();
  await disconnectMongo();
  process.exit(0);
}

process.on("SIGTERM", () => void shutdown("SIGTERM"));
process.on("SIGINT", () => void shutdown("SIGINT"));
