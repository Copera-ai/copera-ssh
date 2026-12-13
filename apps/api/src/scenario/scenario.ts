/**
 * Scripted two-user scenario against a running API (docs/plan.md Phase 3).
 * Self-contained (node: built-ins only) so Node runs it directly:
 *
 *   API_URL=http://127.0.0.1:3000 pnpm -F @termio/api run scenario
 *
 * (entry point: cli.ts)
 *
 * Needs REGISTRATION_MODE=open on the server. Keys are real P-256 points;
 * sealed values are random bytes with the right format byte and length (the
 * server cannot check more). Plaintext markers are never sent; the
 * integration test dumps MongoDB afterwards to prove it.
 */
import { randomBytes } from "node:crypto";

// biome-ignore lint/correctness/useImportExtensions: Node runs these files with type stripping, which needs the real extension.
import { deviceSteps } from "./devices.ts";
import {
  type Actor,
  b64,
  Check,
  client,
  itemBlob,
  itemId,
  type Json,
  label,
  objectId,
  openEvents,
  publicKey,
  sealed,
  sha256,
  // biome-ignore lint/correctness/useImportExtensions: Node runs these files with type stripping, which needs the real extension.
} from "./http.ts";
// biome-ignore lint/correctness/useImportExtensions: Node runs these files with type stripping, which needs the real extension.
import { rotationSteps } from "./rotation.ts";

export const PLAINTEXT_MARKERS = [
  "scenario-host.internal.example",
  "scenario-secret-password",
  "BEGIN OPENSSH PRIVATE KEY scenario",
];

export interface ScenarioOptions {
  /** Server's REFRESH_GRACE_MS; the reuse check waits it out. */
  refreshGraceMs?: number;
  log?: (line: string) => void;
}

export interface ScenarioResult {
  users: { id: string; email: string }[];
  sharedVaultId: string;
  personalVaultId: string;
  /** Last blob sent per `vaultId/itemId` (tombstones excluded). */
  liveBlobs: Map<string, string>;
  /** Every b64 value the scenario sent that the server must store verbatim. */
  sentValues: Set<string>;
  sseEvents: { name: string; data: Record<string, unknown> }[];
}

export async function runScenario(
  baseUrl: string,
  options: ScenarioOptions = {},
): Promise<ScenarioResult> {
  const log = options.log ?? (() => undefined);
  const graceMs = options.refreshGraceMs ?? 30_000;
  const api = client(baseUrl);
  const check = new Check(log);
  const sentValues = new Set<string>();
  const liveBlobs = new Map<string, string>();
  const keep = <T extends string>(value: T): T => {
    sentValues.add(value);
    return value;
  };
  const run = randomBytes(4).toString("hex");

  // --- Accounts and key bundles -------------------------------------------
  check.step("register A and B");
  const register = async (who: string): Promise<Actor> => {
    const email = `scenario-${who}-${run}@example.test`;
    const body = check.status(
      await api("POST", "/auth/register", {
        body: {
          email,
          password: "correct horse battery",
          name: `User ${who}`,
          deviceName: `Mac ${who}`,
          platform: "macos",
        },
      }),
      201,
      `register ${who}`,
    );
    const user = body.user as Json;
    return {
      id: user.id as string,
      email,
      token: body.accessToken as string,
      refreshToken: body.refreshToken as string,
      deviceId: body.deviceId as string,
    };
  };
  const A = await register("a");
  const B = await register("b");

  check.step("upload key bundles (real P-256 keys)");
  const setupKeys = async (user: typeof A) => {
    const proof = randomBytes(32);
    const identityPublicKey = keep(publicKey());
    const bundle = {
      identityPublicKey,
      identityPrivateWrap: keep(sealed(61)),
      recoveryWrap: keep(sealed(61)),
      ownerProofHash: keep(b64(sha256(proof))),
      devicePublicKey: keep(publicKey()),
      deviceGrant: {
        approverPublicKey: keep(publicKey()),
        wrap: keep(sealed(61)),
      },
    };
    check.status(
      await api("PUT", "/keys/bundle", {
        token: user.token,
        proof: b64(randomBytes(32)),
        body: bundle,
      }),
      403,
      "bundle with a proof that does not match the body hash",
      "INVALID_KEY_PROOF",
    );
    check.status(
      await api("PUT", "/keys/bundle", {
        token: user.token,
        proof: b64(proof),
        body: bundle,
      }),
      201,
      "PUT /keys/bundle",
    );
    check.status(
      await api("PUT", "/keys/bundle", {
        token: user.token,
        proof: b64(proof),
        body: bundle,
      }),
      409,
      "second bundle",
      "KEYS_EXIST",
    );
    return { proof: b64(proof), identityPublicKey };
  };
  const keysA = await setupKeys(A);
  const keysB = await setupKeys(B);

  const vaultGrant = (
    userId: string,
    granterId: string,
    keyVersion: number,
  ) => ({
    userId,
    keyVersion,
    granterId,
    ephemeralPublicKey: keep(publicKey()),
    wrap: keep(sealed(61)),
  });

  // --- Vaults --------------------------------------------------------------
  check.step("A creates a personal and a shared vault");
  const personalVaultId = objectId();
  const sharedVaultId = objectId();
  const vaultBody = (id: string, kind: string, name: string) => ({
    id,
    name,
    kind,
    grant: vaultGrant(A.id, A.id, 1),
  });
  check.status(
    await api("POST", "/vaults", {
      token: A.token,
      body: vaultBody(personalVaultId, "personal", "Personal"),
    }),
    403,
    "create vault without X-Key-Proof",
    "INVALID_KEY_PROOF",
  );
  check.status(
    await api("POST", "/vaults", {
      token: A.token,
      proof: keysA.proof,
      body: vaultBody(personalVaultId, "personal", "Personal"),
    }),
    201,
    "personal vault",
  );
  check.status(
    await api("POST", "/vaults", {
      token: A.token,
      proof: keysA.proof,
      body: vaultBody(objectId(), "personal", "Second"),
    }),
    409,
    "second personal vault",
    "PERSONAL_VAULT_EXISTS",
  );
  check.status(
    await api("POST", "/vaults", {
      token: A.token,
      proof: keysA.proof,
      body: vaultBody(sharedVaultId, "shared", "Team"),
    }),
    201,
    "shared vault",
  );

  const streamB = openEvents(baseUrl, B.token);
  await streamB.ready;

  // --- Invitation ----------------------------------------------------------
  check.step("A invites B; commit-then-reveal; grant; pin");
  check.status(
    await api("POST", `/vaults/${personalVaultId}/invites`, {
      token: A.token,
      body: { email: B.email, role: "editor" },
    }),
    400,
    "invite to a personal vault",
    "PERSONAL_VAULT",
  );
  const invite = check.status(
    await api("POST", `/vaults/${sharedVaultId}/invites`, {
      token: A.token,
      body: { email: B.email, role: "editor" },
    }),
    201,
    "invite B",
  );
  const inviteId = invite.id as string;
  const inviteCommitment = (nonce: Buffer) =>
    b64(
      sha256(
        label("invite-commit"),
        Buffer.from(inviteId, "hex"),
        Buffer.from(sharedVaultId, "hex"),
        Buffer.from(keysB.identityPublicKey, "base64url"),
        nonce,
      ),
    );
  const round = async (nI: Buffer) => {
    check.status(
      await api("POST", `/invites/${inviteId}/accept`, {
        token: B.token,
        body: { commitment: inviteCommitment(nI) },
      }),
      200,
      "accept",
    );
    check.status(
      await api("POST", `/invites/${inviteId}/respond`, {
        token: A.token,
        body: { nonce: b64(randomBytes(32)) },
      }),
      200,
      "respond",
    );
  };
  await round(randomBytes(32));
  check.status(
    await api("POST", `/invites/${inviteId}/reveal`, {
      token: B.token,
      body: { nonce: b64(randomBytes(32)) },
    }),
    400,
    "reveal with the wrong nonce",
    "COMMITMENT_MISMATCH",
  );
  const reset = check.status(
    await api("GET", `/invites/${inviteId}`, { token: A.token }),
    200,
    "invite after mismatch",
  );
  check.that(
    reset.status === "pending" && reset.commitment === null,
    "mismatch resets the round",
  );
  const nI = randomBytes(32);
  await round(nI);
  const revealed = check.status(
    await api("POST", `/invites/${inviteId}/reveal`, {
      token: B.token,
      body: { nonce: b64(nI) },
    }),
    200,
    "reveal",
  );
  check.that(revealed.status === "revealed", "invitation revealed");
  check.status(
    await api("POST", `/invites/${inviteId}/reveal`, {
      token: B.token,
      body: { nonce: b64(nI) },
    }),
    409,
    "second reveal",
    "INVITE_STATE",
  );
  check.status(
    await api("POST", `/invites/${inviteId}/respond`, {
      token: A.token,
      body: { nonce: b64(randomBytes(32)) },
    }),
    409,
    "respond after reveal",
    "INVITE_STATE",
  );
  check.status(
    await api("POST", `/vaults/${sharedVaultId}/members/${B.id}/grant`, {
      token: A.token,
      proof: keysA.proof,
      body: {
        inviteId,
        grant: vaultGrant(B.id, A.id, 2),
        memberPin: sealed(94),
      },
    }),
    400,
    "grant at the wrong keyVersion",
    "INVALID_GRANT",
  );
  check.status(
    await api("POST", `/vaults/${sharedVaultId}/members/${B.id}/grant`, {
      token: A.token,
      proof: keysA.proof,
      body: {
        inviteId,
        grant: vaultGrant(B.id, A.id, 1),
        memberPin: keep(sealed(94)),
      },
    }),
    200,
    "grant B",
  );
  const pinned = check.status(
    await api("PUT", `/vaults/${sharedVaultId}/members/me/pin`, {
      token: B.token,
      proof: keysB.proof,
      body: { ownerPin: keep(sealed(94)) },
    }),
    200,
    "B stores ownerPin",
  );
  check.that(
    pinned.ownerPin !== null && pinned.memberPin === null,
    "pin visibility for the member",
  );
  const identity = check.status(
    await api("GET", `/users/${B.id}/identity`, { token: A.token }),
    200,
    "B's identity for A",
  );
  check.that(
    identity.identityPublicKey === keysB.identityPublicKey,
    "identity key matches",
  );

  // --- Items ---------------------------------------------------------------
  check.step("both write items; conflict; tombstone; batch");
  const put = async (
    user: typeof A,
    id: string,
    baseRev: number,
    keyVersion = 1,
  ) => {
    const blob = keep(itemBlob(1 + (baseRev % 3)));
    const reply = await api("PUT", `/vaults/${sharedVaultId}/items/${id}`, {
      token: user.token,
      body: { baseRev, keyVersion, blob },
    });
    if (reply.status === 200) liveBlobs.set(`${sharedVaultId}/${id}`, blob);
    return reply;
  };
  const [i1, i2, i3] = [itemId(), itemId(), itemId()];
  check.status(await put(A, i1, 0), 200, "A creates i1");
  check.status(await put(A, i2, 0), 200, "A creates i2");
  check.status(await put(B, i3, 0), 200, "B creates i3");
  const conflict = check.status(
    await put(B, i1, 0),
    409,
    "B creates i1 again",
    "VERSION_CONFLICT",
  );
  check.that(conflict.rev === 1, "conflict reports the current rev");
  check.status(await put(A, i1, 1), 200, "A updates i1");
  const tomb = check.status(
    await api("DELETE", `/vaults/${sharedVaultId}/items/${i2}`, {
      token: A.token,
      body: { baseRev: 1 },
    }),
    200,
    "A deletes i2",
  );
  check.that(
    tomb.deleted === true && tomb.blob === null,
    "tombstone drops the blob",
  );
  liveBlobs.delete(`${sharedVaultId}/${i2}`);
  const batchIds = Array.from({ length: 5 }, itemId);
  const ops = batchIds.map((id) => ({
    id,
    baseRev: 0,
    blob: keep(itemBlob()),
    deleted: false,
  }));
  const batch = check.status(
    await api("POST", `/vaults/${sharedVaultId}/items/batch`, {
      token: B.token,
      body: { keyVersion: 1, ops },
    }),
    200,
    "B batch-creates 5 items",
  );
  for (const op of ops) liveBlobs.set(`${sharedVaultId}/${op.id}`, op.blob);
  const batchSeqs = new Set((batch.items as Json[]).map((item) => item.seq));
  check.that(batchSeqs.size === 1, "a batch shares one seq");
  const stale = check.status(
    await api("POST", `/vaults/${sharedVaultId}/items/batch`, {
      token: B.token,
      body: {
        keyVersion: 1,
        ops: [
          { id: batchIds[0], baseRev: 0, blob: itemBlob(), deleted: false },
          { id: itemId(), baseRev: 0, blob: itemBlob(), deleted: false },
        ],
      },
    }),
    409,
    "batch with one stale op",
    "VERSION_CONFLICT",
  );
  check.that(
    Array.isArray(stale.conflicts) && (stale.conflicts as Json[]).length === 1,
    "batch reports conflicts",
  );
  await streamB.waitFor(
    (e) =>
      e.name === "vault" &&
      e.data.vaultId === sharedVaultId &&
      (e.data.changeSeq as number) >= 6,
  );

  check.step("B pulls changes with a cursor across pages");
  const seen = new Map<string, Json>();
  let cursor = 0;
  let pages = 0;
  for (;;) {
    const page = check.status(
      await api(
        "GET",
        `/vaults/${sharedVaultId}/changes?cursor=${cursor}&limit=2`,
        { token: B.token },
      ),
      200,
      "changes page",
    );
    for (const item of page.items as Json[]) seen.set(item.id as string, item);
    pages++;
    check.that(
      (page.cursor as number) > cursor || !page.hasMore,
      "cursor advances",
    );
    cursor = page.cursor as number;
    if (!page.hasMore) break;
  }
  const vaultNow = check.status(
    await api("GET", `/vaults/${sharedVaultId}`, { token: B.token }),
    200,
    "vault",
  );
  check.that(
    cursor === vaultNow.changeSeq,
    "final cursor is the vault's changeSeq",
  );
  check.that(pages >= 3, "several pages");
  check.that(seen.size === 8, `all items delivered (${seen.size})`);
  check.that(
    seen.get(i2)?.deleted === true && seen.get(i2)?.blob === null,
    "tombstone delivered",
  );
  check.that(
    seen.get(i1)?.blob === liveBlobs.get(`${sharedVaultId}/${i1}`),
    "blob returned byte-identical",
  );

  check.step("viewer cannot write");
  check.status(
    await api("PATCH", `/vaults/${sharedVaultId}/members/${B.id}`, {
      token: B.token,
      body: { role: "editor" },
    }),
    403,
    "member changes a role",
    "OWNER_ONLY",
  );
  check.status(
    await api("PATCH", `/vaults/${sharedVaultId}/members/${B.id}`, {
      token: A.token,
      body: { role: "viewer" },
    }),
    200,
    "A makes B a viewer",
  );
  check.status(await put(B, itemId(), 0), 403, "viewer write", "READ_ONLY");

  await rotationSteps({
    api,
    check,
    A,
    B,
    keysA,
    sharedVaultId,
    seen,
    i1,
    streamB,
    keep,
    liveBlobs,
    vaultGrant,
    put,
  });
  await deviceSteps({ api, check, A, keysA, keep, graceMs });

  log("Scenario passed");
  return {
    users: [
      { id: A.id, email: A.email },
      { id: B.id, email: B.email },
    ],
    sharedVaultId,
    personalVaultId,
    liveBlobs,
    sentValues,
    sseEvents: streamB.events,
  };
}
