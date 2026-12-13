import type { VaultGrant } from "@termio/common";
import { describe, expect, it } from "vitest";

import type { HTTPError } from "../../infra/http-errors.js";
import {
  checkRotation,
  type RotationInput,
  type RotationState,
} from "./rotation.plan.js";

const owner = "a".repeat(24);
const bob = "b".repeat(24);
const carol = "c".repeat(24);
const blob = "AQ";

const grant = (
  userId: string,
  keyVersion = 2,
  granterId = owner,
): VaultGrant => ({
  userId,
  keyVersion,
  granterId,
  ephemeralPublicKey: "E",
  wrap: "W",
});

const state = (): RotationState => ({
  ownerId: owner,
  keyVersion: 1,
  memberIds: [owner, bob, carol],
  liveItems: new Map([
    ["item1", 3],
    ["item2", 1],
  ]),
});

const input = (patch: Partial<RotationInput> = {}): RotationInput => ({
  fromKeyVersion: 1,
  keyVersion: 2,
  removeUserIds: [bob],
  grants: [grant(owner), grant(carol)],
  items: [
    { id: "item1", baseRev: 3, blob },
    { id: "item2", baseRev: 1, blob },
  ],
  ...patch,
});

function errorOf(fn: () => void): HTTPError | undefined {
  try {
    fn();
    return undefined;
  } catch (error) {
    return error as HTTPError;
  }
}

describe("checkRotation (docs/E2E.md §9.2)", () => {
  it("accepts a complete rotation", () => {
    const plan = checkRotation(state(), input());
    expect(plan.remaining).toEqual([owner, carol]);
    expect([...plan.grants.keys()]).toEqual([owner, carol]);
  });

  it("rejects a stale fromKeyVersion with the current one", () => {
    const error = errorOf(() =>
      checkRotation(state(), input({ fromKeyVersion: 2, keyVersion: 3 })),
    );
    expect(error).toMatchObject({
      statusCode: 409,
      code: "KEY_VERSION_MISMATCH",
      extras: { keyVersion: 1 },
    });
  });

  it("requires keyVersion = fromKeyVersion + 1", () => {
    expect(
      errorOf(() => checkRotation(state(), input({ keyVersion: 3 })))?.code,
    ).toBe("INVALID_GRANT");
  });

  it("rejects a missing grant for a remaining member", () => {
    const error = errorOf(() =>
      checkRotation(state(), input({ grants: [grant(owner)] })),
    );
    expect(error).toMatchObject({ statusCode: 409, code: "ROTATION_MISMATCH" });
  });

  it("rejects a grant for a removed member or a stranger", () => {
    for (const extra of [bob, "d".repeat(24)]) {
      const error = errorOf(() =>
        checkRotation(
          state(),
          input({ grants: [grant(owner), grant(carol), grant(extra)] }),
        ),
      );
      expect(error?.code).toBe("ROTATION_MISMATCH");
    }
  });

  it("rejects grants at the wrong keyVersion or by someone else", () => {
    expect(
      errorOf(() =>
        checkRotation(
          state(),
          input({ grants: [grant(owner), grant(carol, 1)] }),
        ),
      )?.code,
    ).toBe("INVALID_GRANT");
    expect(
      errorOf(() =>
        checkRotation(
          state(),
          input({ grants: [grant(owner), grant(carol, 2, carol)] }),
        ),
      )?.code,
    ).toBe("INVALID_GRANT");
  });

  it("rejects a missing live item, an unknown or duplicated item", () => {
    expect(
      errorOf(() =>
        checkRotation(
          state(),
          input({ items: [{ id: "item1", baseRev: 3, blob }] }),
        ),
      )?.code,
    ).toBe("ROTATION_MISMATCH");
    expect(
      errorOf(() =>
        checkRotation(
          state(),
          input({
            items: [
              { id: "item1", baseRev: 3, blob },
              { id: "item2", baseRev: 1, blob },
              { id: "ghost", baseRev: 1, blob },
            ],
          }),
        ),
      )?.code,
    ).toBe("ROTATION_MISMATCH");
    expect(
      errorOf(() =>
        checkRotation(
          state(),
          input({
            items: [
              { id: "item1", baseRev: 3, blob },
              { id: "item1", baseRev: 3, blob },
            ],
          }),
        ),
      )?.code,
    ).toBe("ROTATION_MISMATCH");
  });

  it("reports every stale baseRev as VERSION_CONFLICT", () => {
    const error = errorOf(() =>
      checkRotation(
        state(),
        input({
          items: [
            { id: "item1", baseRev: 2, blob },
            { id: "item2", baseRev: 1, blob },
          ],
        }),
      ),
    );
    expect(error).toMatchObject({
      code: "VERSION_CONFLICT",
      extras: { conflicts: [{ id: "item1", rev: 3 }] },
    });
  });

  it("never removes the owner or a non-member", () => {
    expect(
      errorOf(() => checkRotation(state(), input({ removeUserIds: [owner] })))
        ?.code,
    ).toBe("ROTATION_MISMATCH");
    expect(
      errorOf(() =>
        checkRotation(state(), input({ removeUserIds: ["d".repeat(24)] })),
      )?.code,
    ).toBe("ROTATION_MISMATCH");
  });
});
