import mongoose, { type ClientSession, Types } from "mongoose";

import { Env } from "./env.js";
import { HTTP503Error } from "./http-errors.js";
import { createLogger } from "./logger.js";

const log = createLogger("mongoose");

export async function connectMongo(
  uri: string = Env.MONGODB_URI,
  dbName: string = Env.MONGODB_DB,
): Promise<void> {
  mongoose.set("strictQuery", true);
  await mongoose.connect(uri, { dbName });
  // Collections must exist before the first transaction writes to them.
  const { ensureModels } = await import("../models/index.js");
  await ensureModels();
  log.info({ db: dbName }, "MongoDB connected");
}

export async function disconnectMongo(): Promise<void> {
  await mongoose.disconnect();
  log.info("MongoDB disconnected");
}

export function isDuplicateKeyError(error: unknown): boolean {
  return (
    typeof error === "object" &&
    error !== null &&
    "code" in error &&
    (error as { code: unknown }).code === 11000
  );
}

/** A 24-hex id as an ObjectId, or null. */
export function toObjectId(id: string): Types.ObjectId | null {
  return /^[0-9a-f]{24}$/i.test(id) ? new Types.ObjectId(id) : null;
}

const DEFAULT_MAX_ATTEMPTS = 8;
const COMMIT_ATTEMPTS = 3;
const BACKOFF_BASE_MS = 25;
const BACKOFF_CAP_MS = 1000;

const locks = new Map<string, Promise<void>>();

/** Runs `fn` after every earlier call with the same key has settled (FIFO). */
async function withLock<T>(key: string, fn: () => Promise<T>): Promise<T> {
  const previous = locks.get(key) ?? Promise.resolve();
  let release!: () => void;
  const current = new Promise<void>((resolve) => {
    release = resolve;
  });
  const tail = previous.then(() => current);
  locks.set(key, tail);
  await previous;
  try {
    return await fn();
  } finally {
    release();
    if (locks.get(key) === tail) locks.delete(key);
  }
}

function hasLabel(error: unknown, label: string): boolean {
  return (
    error instanceof mongoose.mongo.MongoError && error.hasErrorLabel(label)
  );
}

function backoff(attempt: number): Promise<void> {
  const ceiling = Math.min(BACKOFF_CAP_MS, BACKOFF_BASE_MS * 2 ** attempt);
  return new Promise((resolve) => setTimeout(resolve, Math.random() * ceiling));
}

async function commit(session: ClientSession): Promise<void> {
  for (let attempt = 1; ; attempt++) {
    try {
      await session.commitTransaction();
      return;
    } catch (error) {
      if (
        attempt < COMMIT_ATTEMPTS &&
        hasLabel(error, "UnknownTransactionCommitResult")
      ) {
        continue;
      }
      throw error;
    }
  }
}

async function runTransaction<T>(
  fn: (session: ClientSession) => Promise<T>,
): Promise<T> {
  const session = await mongoose.startSession();
  try {
    for (let attempt = 1; ; attempt++) {
      session.startTransaction();
      try {
        const result = await fn(session);
        await commit(session);
        return result;
      } catch (error) {
        if (session.inTransaction()) {
          await session.abortTransaction().catch(() => undefined);
        }
        if (!hasLabel(error, "TransientTransactionError")) throw error;
        if (attempt >= DEFAULT_MAX_ATTEMPTS) {
          log.warn({ attempts: attempt }, "Transaction gave up");
          const busy = new HTTP503Error(
            "Too many changes at once, try again",
            "WRITE_CONFLICT",
          );
          busy.retryAfter = 1;
          throw busy;
        }
        await backoff(attempt);
      }
    }
  } finally {
    await session.endSession();
  }
}

/**
 * Runs `fn` in a transaction, retried on transient errors. With `lockKey`
 * (a vault id), transactions on the same key run one at a time in this
 * process: they all bump the vault's `changeSeq` and would conflict anyway.
 * `fn` may run more than once: no side effects outside MongoDB.
 */
export function withTransaction<T>(
  fn: (session: ClientSession) => Promise<T>,
  lockKey?: string,
): Promise<T> {
  const run = () => runTransaction(fn);
  return lockKey ? withLock(lockKey, run) : run();
}
