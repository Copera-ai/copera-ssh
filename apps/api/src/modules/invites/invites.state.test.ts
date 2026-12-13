import { describe, expect, it } from "vitest";

import { HTTPError } from "../../infra/http-errors.js";
import {
  ACTION_RULES,
  assertTransition,
  effectiveStatus,
  effectiveStatusFilter,
  type InviteAction,
  normalized,
  ROUND_TTL_MS,
} from "./invites.state.js";

const now = new Date("2026-12-13T12:00:00Z");
const later = (ms: number) => new Date(now.getTime() + ms);

function errorOf(fn: () => void): HTTPError | undefined {
  try {
    fn();
    return undefined;
  } catch (error) {
    return error as HTTPError;
  }
}

describe("invitation effective status", () => {
  it("keeps a live round", () => {
    const doc = {
      status: "responded" as const,
      expiresAt: later(1e9),
      roundExpiresAt: later(1000),
    };
    expect(effectiveStatus(doc, now)).toBe("responded");
  });

  it("returns a lapsed round to pending (30 min)", () => {
    const doc = {
      status: "revealed" as const,
      expiresAt: later(1e9),
      roundExpiresAt: later(-1),
      commitment: "c",
      ownerNonce: "o",
    };
    expect(effectiveStatus(doc, now)).toBe("pending");
    expect(normalized(doc, now)).toMatchObject({
      status: "pending",
      commitment: null,
      ownerNonce: null,
      roundExpiresAt: null,
    });
    expect(ROUND_TTL_MS).toBe(30 * 60 * 1000);
  });

  it("expires open invitations after expiresAt, never terminal ones", () => {
    expect(
      effectiveStatus({ status: "pending", expiresAt: later(-1) }, now),
    ).toBe("expired");
    expect(
      effectiveStatus(
        {
          status: "accepted",
          expiresAt: later(-1),
          roundExpiresAt: later(1000),
        },
        now,
      ),
    ).toBe("expired");
    expect(
      effectiveStatus({ status: "completed", expiresAt: later(-1) }, now),
    ).toBe("completed");
    expect(
      effectiveStatus({ status: "declined", expiresAt: later(-1) }, now),
    ).toBe("declined");
  });
});

describe("invitation transitions (single-shot rule, docs/E2E.md §7.2)", () => {
  const all = [
    "pending",
    "accepted",
    "responded",
    "revealed",
    "completed",
    "declined",
    "cancelled",
  ] as const;
  const allowed = (action: InviteAction) =>
    all.filter((s) => errorOf(() => assertTransition(action, s)) === undefined);

  it("accept only from pending", () => {
    expect(allowed("accept")).toEqual(["pending"]);
  });

  it("respond only from accepted (never after revealed)", () => {
    expect(allowed("respond")).toEqual(["accepted"]);
  });

  it("reveal only from responded (no second reveal)", () => {
    expect(allowed("reveal")).toEqual(["responded"]);
  });

  it("grant only from revealed", () => {
    expect(allowed("grant")).toEqual(["revealed"]);
  });

  it("restart, decline and cancel from any open state", () => {
    for (const action of ["restart", "decline", "cancel"] as const) {
      expect(allowed(action)).toEqual([
        "pending",
        "accepted",
        "responded",
        "revealed",
      ]);
    }
  });

  it("answers 409 INVITE_STATE and 410 INVITE_EXPIRED", () => {
    expect(errorOf(() => assertTransition("reveal", "revealed"))).toMatchObject(
      {
        statusCode: 409,
        code: "INVITE_STATE",
      },
    );
    expect(errorOf(() => assertTransition("accept", "expired"))).toMatchObject({
      statusCode: 410,
      code: "INVITE_EXPIRED",
    });
  });

  it("assigns each step to the right party", () => {
    expect(ACTION_RULES.accept.actors).toEqual(["invitee"]);
    expect(ACTION_RULES.respond.actors).toEqual(["owner"]);
    expect(ACTION_RULES.reveal.actors).toEqual(["invitee"]);
    expect(ACTION_RULES.grant.actors).toEqual(["owner"]);
    expect(ACTION_RULES.decline.actors).toEqual(["invitee"]);
    expect(ACTION_RULES.cancel.actors).toEqual(["owner"]);
    expect(ACTION_RULES.restart.actors).toEqual(["owner", "invitee"]);
  });
});

describe("effectiveStatusFilter", () => {
  it("matches lapsed rounds as pending and requires an unexpired invitation", () => {
    const filter = effectiveStatusFilter(["pending"], now);
    expect(filter.expiresAt).toEqual({ $gt: now });
    expect(filter.$or).toEqual([
      { status: "pending" },
      {
        status: { $in: ["accepted", "responded", "revealed"] },
        $or: [{ roundExpiresAt: null }, { roundExpiresAt: { $lte: now } }],
      },
    ]);
  });

  it("requires a live round for round states", () => {
    expect(effectiveStatusFilter(["responded"], now).$or).toEqual([
      { status: "responded", roundExpiresAt: { $gt: now } },
    ]);
  });
});
