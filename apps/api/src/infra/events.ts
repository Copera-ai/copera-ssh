import { EventEmitter } from "node:events";

import type { SyncEventMap, SyncEventName } from "@termio/common";

import { createLogger } from "./logger.js";

const log = createLogger("events");

export interface SyncEnvelope<N extends SyncEventName = SyncEventName> {
  name: N;
  data: SyncEventMap[N];
}

export type SyncListener = (event: SyncEnvelope) => void;

/**
 * Per-user fan-out for SSE (`GET /sync/events`). In-process: the API runs as
 * a single instance. A broker (Redis pub/sub, Mongo change streams) can
 * replace it by implementing this interface; publishers only call
 * `publish` after their transaction committed.
 */
export interface EventBus {
  publish<N extends SyncEventName>(
    userIds: Iterable<string>,
    name: N,
    data: SyncEventMap[N],
  ): void;
  subscribe(userId: string, listener: SyncListener): () => void;
  listenerCount(userId: string): number;
  /** Tells open streams of these sessions to close (logout, revoke, reuse). */
  revokeSessions(sessionIds: Iterable<string>): void;
  onSessionRevoked(sessionId: string, listener: () => void): () => void;
}

export function createInProcessBus(): EventBus {
  const emitter = new EventEmitter();
  emitter.setMaxListeners(0);
  const revocations = new EventEmitter();
  revocations.setMaxListeners(0);
  return {
    publish(userIds, name, data) {
      const event = { name, data } as SyncEnvelope;
      for (const userId of new Set(userIds)) {
        try {
          emitter.emit(userId, event);
        } catch (error) {
          log.error({ err: error, event: name }, "SSE listener failed");
        }
      }
    },
    subscribe(userId, listener) {
      emitter.on(userId, listener);
      return () => {
        emitter.off(userId, listener);
      };
    },
    listenerCount(userId) {
      return emitter.listenerCount(userId);
    },
    revokeSessions(sessionIds) {
      for (const id of sessionIds) revocations.emit(id);
    },
    onSessionRevoked(sessionId, listener) {
      revocations.on(sessionId, listener);
      return () => {
        revocations.off(sessionId, listener);
      };
    },
  };
}

export const Events: EventBus = createInProcessBus();
