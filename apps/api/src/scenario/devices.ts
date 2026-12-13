import { randomBytes } from "node:crypto";

import {
  type Actor,
  type ActorKeys,
  type Api,
  b64,
  type Check,
  label,
  publicKey,
  sealed,
  sha256,
  sleep,
  // biome-ignore lint/correctness/useImportExtensions: Node runs these files with type stripping, which needs the real extension.
} from "./http.ts";

export interface DeviceContext {
  api: Api;
  check: Check;
  A: Actor;
  keysA: ActorKeys;
  keep: <T extends string>(value: T) => T;
  graceMs: number;
}

/** Pairing, device revocation and refresh-token reuse for user A. */
export async function deviceSteps(ctx: DeviceContext): Promise<void> {
  const { api, check, A, keysA, keep, graceMs } = ctx;
  // --- Pairing -------------------------------------------------------------
  check.step("pairing: a new device of A is approved by A's first device");
  const login = async (deviceName: string) =>
    check.status(
      await api("POST", "/auth/login", {
        body: {
          email: A.email,
          password: "correct horse battery",
          deviceName,
          platform: "macos",
        },
      }),
      200,
      `login ${deviceName}`,
    );
  const fresh = await login("Mac a2");
  const freshToken = fresh.accessToken as string;
  const devicePub = keep(publicKey());
  const nD = randomBytes(32);
  const commitment = b64(
    sha256(label("pair-commit"), Buffer.from(devicePub, "base64url"), nD),
  );
  const pairing = check.status(
    await api("POST", "/keys/pairing", {
      token: freshToken,
      body: { devicePublicKey: devicePub, commitment },
    }),
    201,
    "pairing request",
  );
  const pairingId = pairing.id as string;
  check.status(
    await api("POST", `/keys/pairing/${pairingId}/respond`, {
      token: freshToken,
      body: { approverPublicKey: publicKey() },
    }),
    403,
    "new device approves itself",
  );
  check.status(
    await api("POST", `/keys/pairing/${pairingId}/respond`, {
      token: A.token,
      body: { approverPublicKey: keep(publicKey()) },
    }),
    200,
    "respond",
  );
  check.status(
    await api("POST", `/keys/pairing/${pairingId}/reveal`, {
      token: freshToken,
      body: { nonce: b64(nD) },
    }),
    200,
    "reveal",
  );
  check.status(
    await api("POST", `/keys/pairing/${pairingId}/approve`, {
      token: A.token,
      proof: keysA.proof,
      body: { wrap: keep(sealed(61)) },
    }),
    200,
    "approve",
  );
  const deviceKeys = check.status(
    await api("GET", "/keys/device", { token: freshToken }),
    200,
    "new device keys",
  );
  check.that(
    deviceKeys.publicKey === devicePub && deviceKeys.grant !== null,
    "grant delivered to the new device",
  );

  check.step("device revoke kills that device's sessions");
  check.status(
    await api("DELETE", `/devices/${fresh.deviceId as string}`, {
      token: A.token,
    }),
    204,
    "revoke device",
  );
  check.status(
    await api("GET", "/me", { token: freshToken }),
    401,
    "revoked device's access token",
    "INVALID_SESSION",
  );
  check.status(
    await api("POST", "/auth/refresh", {
      body: { refreshToken: fresh.refreshToken },
    }),
    401,
    "revoked device's refresh token",
  );

  check.step("refresh-token reuse revokes the family");
  const third = await login("Mac a3");
  const t2 = check.status(
    await api("POST", "/auth/refresh", {
      body: { refreshToken: third.refreshToken },
    }),
    200,
    "refresh",
  );
  const race = await api("POST", "/auth/refresh", {
    body: { refreshToken: third.refreshToken },
  });
  if (race.status === 409) {
    check.status(race, 409, "reuse inside the grace window", "REFRESH_RACE");
    await sleep(graceMs + 250);
  }
  check.status(
    await api("POST", "/auth/refresh", {
      body: { refreshToken: third.refreshToken },
    }),
    401,
    "reuse after the window",
    "INVALID_SESSION",
  );
  check.status(
    await api("POST", "/auth/refresh", {
      body: { refreshToken: t2.refreshToken },
    }),
    401,
    "newest token of the revoked family",
  );
  check.status(
    await api("GET", "/me", { token: t2.accessToken as string }),
    401,
    "access token of the revoked family",
  );
  check.status(
    await api("GET", "/me", { token: A.token }),
    200,
    "A's first device is unaffected",
  );
}
