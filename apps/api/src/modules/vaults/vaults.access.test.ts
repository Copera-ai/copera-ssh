import { describe, expect, it } from "vitest";

import { HTTPError } from "../../infra/http-errors.js";
import { assertAccess } from "./vaults.access.js";

function codeOf(fn: () => void): string | undefined {
  try {
    fn();
    return undefined;
  } catch (error) {
    return (error as HTTPError).code;
  }
}

describe("assertAccess (role guard)", () => {
  it("lets every role read", () => {
    for (const role of ["owner", "editor", "viewer"] as const) {
      expect(codeOf(() => assertAccess(role, "read"))).toBeUndefined();
    }
  });

  it("lets owners and editors write, not viewers", () => {
    expect(codeOf(() => assertAccess("owner", "write"))).toBeUndefined();
    expect(codeOf(() => assertAccess("editor", "write"))).toBeUndefined();
    expect(codeOf(() => assertAccess("viewer", "write"))).toBe("READ_ONLY");
  });

  it("keeps owner operations to the owner", () => {
    expect(codeOf(() => assertAccess("owner", "owner"))).toBeUndefined();
    expect(codeOf(() => assertAccess("editor", "owner"))).toBe("OWNER_ONLY");
    expect(codeOf(() => assertAccess("viewer", "owner"))).toBe("OWNER_ONLY");
  });

  it("answers 403", () => {
    try {
      assertAccess("viewer", "write");
    } catch (error) {
      expect(error).toBeInstanceOf(HTTPError);
      expect((error as HTTPError).statusCode).toBe(403);
    }
  });
});
