import "reflect-metadata";

import type { AddressInfo } from "node:net";

import type { FastifyInstance } from "fastify";
import mongoose from "mongoose";
import { describe } from "vitest";

import { connectMongo, disconnectMongo } from "../infra/mongoose.js";
import { buildServer } from "../infra/server.js";

/** Integration suites run only when MONGODB_URI_TEST is set. */
export const describeIntegration = process.env.MONGODB_URI_TEST
  ? describe
  : describe.skip;

export interface Harness {
  baseUrl: string;
  server: FastifyInstance;
  db: NonNullable<typeof mongoose.connection.db>;
  close(): Promise<void>;
}

/** Connects to the run's random database and serves the API on a free port. */
export async function startApi(): Promise<Harness> {
  await connectMongo();
  const server = await buildServer();
  await server.listen({ port: 0, host: "127.0.0.1" });
  const { port } = server.server.address() as AddressInfo;
  const db = mongoose.connection.db;
  if (!db) throw new Error("No database handle");
  return {
    baseUrl: `http://127.0.0.1:${port}`,
    server,
    db,
    async close() {
      // Hijacked SSE responses would otherwise keep close() waiting.
      server.server.closeAllConnections();
      await server.close();
      await disconnectMongo();
    },
  };
}
