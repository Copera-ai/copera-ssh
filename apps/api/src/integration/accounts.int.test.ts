import { randomBytes } from "node:crypto";

import { afterAll, beforeAll, expect, it } from "vitest";

import {
  b64,
  type Client,
  label,
  makeClient,
  newUser,
  objectId,
  PASSWORD,
  publicKey,
  sealed,
  sha256,
  vaultGrant,
} from "./client.js";
import { describeIntegration, type Harness, startApi } from "./harness.js";

describeIntegration("accounts, devices and keys", () => {
  let h: Harness;
  let api: Client;

  beforeAll(async () => {
    h = await startApi();
    api = makeClient(h.baseUrl);
  });
  afterAll(async () => {
    await h?.close();
  });

  const login = (email: string, extra: Record<string, unknown> = {}) =>
    api("POST", "/auth/login", {
      body: {
        email,
        password: PASSWORD,
        deviceName: "Other",
        platform: "macos",
        ...extra,
      },
    });

  it("rejects duplicate emails and wrong passwords", async () => {
    const user = await newUser(api, false);
    const dup = await api("POST", "/auth/register", {
      body: {
        email: user.email,
        password: PASSWORD,
        name: "X",
        deviceName: "M",
        platform: "web",
      },
    });
    expect(dup).toMatchObject({ status: 409, body: { code: "EMAIL_TAKEN" } });
    const bad = await api("POST", "/auth/login", {
      body: {
        email: user.email,
        password: "nope",
        deviceName: "M",
        platform: "web",
      },
    });
    expect(bad).toMatchObject({
      status: 401,
      body: { code: "INVALID_CREDENTIALS" },
    });
  });

  it("reuses a remembered device only for the same user and platform", async () => {
    const user = await newUser(api, false);
    const again = await login(user.email, { deviceId: user.deviceId });
    expect(again.body.deviceId).toBe(user.deviceId);
    const web = await login(user.email, {
      deviceId: user.deviceId,
      platform: "web",
    });
    expect(web.body.deviceId).not.toBe(user.deviceId);
    const other = await newUser(api, false);
    const stolen = await login(other.email, { deviceId: user.deviceId });
    expect(stolen.body.deviceId).not.toBe(user.deviceId);
  });

  it("logout deletes the device and kills its session only", async () => {
    const user = await newUser(api);
    const second = await login(user.email);
    expect(
      (await api("POST", "/auth/logout", { token: second.body.accessToken }))
        .status,
    ).toBe(204);
    expect(
      (await api("GET", "/me", { token: second.body.accessToken })).status,
    ).toBe(401);
    const devices = await api("GET", "/devices", { token: user.token });
    expect(devices.body.map((d: { id: string }) => d.id)).toEqual([
      user.deviceId,
    ]);
    expect(devices.body[0]).toMatchObject({
      current: true,
      hasGrant: true,
      signedIn: true,
    });
  });

  it("password change needs the current password and revokes other sessions", async () => {
    const user = await newUser(api, false);
    const second = await login(user.email);
    const wrong = await api("PUT", "/auth/password", {
      token: user.token,
      body: { currentPassword: "nope", newPassword: "another long password" },
    });
    expect(wrong).toMatchObject({
      status: 403,
      body: { code: "WRONG_PASSWORD" },
    });
    const ok = await api("PUT", "/auth/password", {
      token: user.token,
      body: { currentPassword: PASSWORD, newPassword: "another long password" },
    });
    expect(ok.status).toBe(204);
    expect((await api("GET", "/me", { token: user.token })).status).toBe(200);
    expect(
      (await api("GET", "/me", { token: second.body.accessToken })).status,
    ).toBe(401);
    expect((await login(user.email)).status).toBe(401);
  });

  it("sign-out-all keeps only the caller's session", async () => {
    const user = await newUser(api, false);
    const second = await login(user.email);
    const res = await api("POST", "/devices/sign-out-all", {
      token: user.token,
    });
    expect(res.body).toEqual({ revoked: 1 });
    expect(
      (await api("GET", "/me", { token: second.body.accessToken })).status,
    ).toBe(401);
    expect((await api("GET", "/me", { token: user.token })).status).toBe(200);
  });

  it("me, PATCH me, hasKeys", async () => {
    const user = await newUser(api);
    const me = await api("PATCH", "/me", {
      token: user.token,
      body: { name: "Renamed" },
    });
    expect(me.body).toMatchObject({
      name: "Renamed",
      hasKeys: true,
      email: user.email,
    });
  });

  it("key routes: bundle 404 before setup, recovery and device need the proof", async () => {
    const fresh = await newUser(api, false);
    expect(
      (await api("GET", "/keys/bundle", { token: fresh.token })).status,
    ).toBe(404);
    const vault = await api("POST", "/vaults", {
      token: fresh.token,
      proof: fresh.proof,
      body: {
        id: objectId(),
        name: "V",
        kind: "shared",
        grant: vaultGrant(fresh.id, fresh.id, 1),
      },
    });
    expect(vault).toMatchObject({
      status: 403,
      body: { code: "INVALID_KEY_PROOF" },
    });

    const user = await newUser(api);
    const notOnCurve = Buffer.from(publicKey(), "base64url");
    notOnCurve[64] = notOnCurve[64]! ^ 1;
    const bad = await api("PUT", "/keys/device", {
      token: user.token,
      proof: user.proof,
      body: {
        publicKey: b64(notOnCurve),
        grant: { approverPublicKey: publicKey(), wrap: sealed(61) },
      },
    });
    expect(bad).toMatchObject({ status: 400, body: { code: "INVALID_KEY" } });
    const wrongFormat = await api("PUT", "/keys/recovery", {
      token: user.token,
      proof: user.proof,
      body: { recoveryWrap: b64(Buffer.alloc(61, 2)) },
    });
    expect(wrongFormat).toMatchObject({
      status: 400,
      body: { code: "VALIDATION_ERROR" },
    });
    const recovery = sealed(61);
    expect(
      (
        await api("PUT", "/keys/recovery", {
          token: user.token,
          body: { recoveryWrap: recovery },
        })
      ).status,
    ).toBe(403);
    expect(
      (
        await api("PUT", "/keys/recovery", {
          token: user.token,
          proof: user.proof,
          body: { recoveryWrap: recovery },
        })
      ).status,
    ).toBe(204);
    expect(
      (await api("GET", "/keys/bundle", { token: user.token })).body
        .recoveryWrap,
    ).toBe(recovery);
  });

  it("pairing: a wrong reveal denies the request; 5 per hour", async () => {
    const user = await newUser(api);
    const fresh = await login(user.email);
    const token = fresh.body.accessToken as string;
    const devicePub = publicKey();
    const nD = randomBytes(32);
    const commitment = b64(
      sha256(label("pair-commit"), Buffer.from(devicePub, "base64url"), nD),
    );
    const create = () =>
      api("POST", "/keys/pairing", {
        token,
        body: { devicePublicKey: devicePub, commitment },
      });
    const first = await create();
    expect(first.status).toBe(201);
    const id = first.body.id as string;
    await api("POST", `/keys/pairing/${id}/respond`, {
      token: user.token,
      body: { approverPublicKey: publicKey() },
    });
    const wrong = await api("POST", `/keys/pairing/${id}/reveal`, {
      token,
      body: { nonce: b64(randomBytes(32)) },
    });
    expect(wrong).toMatchObject({
      status: 400,
      body: { code: "COMMITMENT_MISMATCH" },
    });
    const after = await api("GET", `/keys/pairing/${id}`, {
      token: user.token,
    });
    expect(after.body.status).toBe("denied");
    const retry = await api("POST", `/keys/pairing/${id}/reveal`, {
      token,
      body: { nonce: b64(nD) },
    });
    expect(retry).toMatchObject({
      status: 409,
      body: { code: "PAIRING_STATE" },
    });
    for (let i = 0; i < 4; i++) expect((await create()).status).toBe(201);
    expect(await create()).toMatchObject({
      status: 429,
      body: { code: "RATE_LIMITED" },
    });
    const open = await api("GET", "/keys/pairing?status=open", {
      token: user.token,
    });
    expect(open.body.items).toHaveLength(1);
  });

  it("identity is visible to co-members only", async () => {
    const a = await newUser(api);
    const stranger = await newUser(api);
    expect(
      (await api("GET", `/users/${a.id}/identity`, { token: stranger.token }))
        .status,
    ).toBe(404);
    expect(
      (await api("GET", `/users/${a.id}/identity`, { token: a.token })).body
        .identityPublicKey,
    ).toBe(a.identityPublicKey);
  });

  it("ends a session's open SSE stream when the session is revoked", async () => {
    const user = await newUser(api, false);
    const second = await login(user.email);
    const res = await fetch(`${h.baseUrl}/api/sync/events`, {
      headers: { authorization: `Bearer ${second.body.accessToken}` },
    });
    expect(res.status).toBe(200);
    const reader = res.body!.getReader();
    await reader.read(); // "retry: 3000"
    await api("DELETE", `/devices/${second.body.deviceId}`, {
      token: user.token,
    });
    let done = false;
    for (let i = 0; i < 5 && !done; i++) done = (await reader.read()).done;
    expect(done).toBe(true);
  });

  it("refuses pairing from a device that already holds keys", async () => {
    const user = await newUser(api);
    const res = await api("POST", "/keys/pairing", {
      token: user.token,
      body: { devicePublicKey: publicKey(), commitment: b64(randomBytes(32)) },
    });
    expect(res).toMatchObject({ status: 409, body: { code: "PAIRING_STATE" } });
  });
});
