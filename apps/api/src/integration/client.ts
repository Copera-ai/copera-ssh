import { createECDH, createHash, randomBytes } from "node:crypto";

export const b64 = (bytes: Uint8Array) =>
  Buffer.from(bytes).toString("base64url");
export const sha256 = (...parts: Uint8Array[]) => {
  const hash = createHash("sha256");
  for (const part of parts) hash.update(part);
  return hash.digest();
};
export const label = (name: string) => Buffer.from(`termio/v1/${name}`, "utf8");
export const objectId = () => randomBytes(12).toString("hex");

export function publicKey(): string {
  const ecdh = createECDH("prime256v1");
  ecdh.generateKeys();
  return b64(ecdh.getPublicKey(undefined, "uncompressed"));
}

export function sealed(size: number): string {
  const bytes = randomBytes(size);
  bytes[0] = 0x01;
  return b64(bytes);
}

// biome-ignore lint/suspicious/noExplicitAny: loosely typed JSON in assertions.
export type Json = Record<string, any>;
export interface Reply {
  status: number;
  body: Json;
}

export function makeClient(baseUrl: string) {
  return async function call(
    method: string,
    path: string,
    options: { token?: string; proof?: string; body?: unknown } = {},
  ): Promise<Reply> {
    const headers: Record<string, string> = {};
    if (options.token) headers.authorization = `Bearer ${options.token}`;
    if (options.proof) headers["x-key-proof"] = options.proof;
    if (options.body !== undefined)
      headers["content-type"] = "application/json";
    const res = await fetch(`${baseUrl}/api${path}`, {
      method,
      headers,
      body:
        options.body === undefined ? undefined : JSON.stringify(options.body),
    });
    const text = await res.text();
    return { status: res.status, body: text ? (JSON.parse(text) as Json) : {} };
  };
}

export type Client = ReturnType<typeof makeClient>;

export interface TestUser {
  id: string;
  email: string;
  token: string;
  refreshToken: string;
  deviceId: string;
  proof: string;
  identityPublicKey: string;
}

export const PASSWORD = "correct horse battery";

/** Registers a user and (by default) uploads a key bundle. */
export async function newUser(api: Client, withKeys = true): Promise<TestUser> {
  const email = `it-${randomBytes(6).toString("hex")}@example.test`;
  const reg = await api("POST", "/auth/register", {
    body: {
      email,
      password: PASSWORD,
      name: "IT",
      deviceName: "Mac",
      platform: "macos",
    },
  });
  if (reg.status !== 201)
    throw new Error(`register: ${reg.status} ${JSON.stringify(reg.body)}`);
  const proof = randomBytes(32);
  const identityPublicKey = publicKey();
  const user: TestUser = {
    id: reg.body.user.id,
    email,
    token: reg.body.accessToken,
    refreshToken: reg.body.refreshToken,
    deviceId: reg.body.deviceId,
    proof: b64(proof),
    identityPublicKey,
  };
  if (withKeys) {
    const res = await api("PUT", "/keys/bundle", {
      token: user.token,
      proof: user.proof,
      body: {
        identityPublicKey,
        identityPrivateWrap: sealed(61),
        recoveryWrap: sealed(61),
        ownerProofHash: b64(sha256(proof)),
        devicePublicKey: publicKey(),
        deviceGrant: { approverPublicKey: publicKey(), wrap: sealed(61) },
      },
    });
    if (res.status !== 201)
      throw new Error(`bundle: ${res.status} ${JSON.stringify(res.body)}`);
  }
  return user;
}

export const vaultGrant = (
  userId: string,
  granterId: string,
  keyVersion: number,
) => ({
  userId,
  keyVersion,
  granterId,
  ephemeralPublicKey: publicKey(),
  wrap: sealed(61),
});

export async function newVault(
  api: Client,
  owner: TestUser,
  kind = "shared",
): Promise<string> {
  const id = objectId();
  const res = await api("POST", "/vaults", {
    token: owner.token,
    proof: owner.proof,
    body: { id, name: "Vault", kind, grant: vaultGrant(owner.id, owner.id, 1) },
  });
  if (res.status !== 201)
    throw new Error(`vault: ${res.status} ${JSON.stringify(res.body)}`);
  return id;
}

export function inviteCommitment(
  inviteId: string,
  vaultId: string,
  inviteePub: string,
  nonce: Buffer,
) {
  return b64(
    sha256(
      label("invite-commit"),
      Buffer.from(inviteId, "hex"),
      Buffer.from(vaultId, "hex"),
      Buffer.from(inviteePub, "base64url"),
      nonce,
    ),
  );
}

/** Full invitation through grant + pin; returns the invitation id. */
export async function addMember(
  api: Client,
  owner: TestUser,
  member: TestUser,
  vaultId: string,
  role = "editor",
): Promise<string> {
  const invite = await api("POST", `/vaults/${vaultId}/invites`, {
    token: owner.token,
    body: { email: member.email, role },
  });
  const id = invite.body.id as string;
  const nI = randomBytes(32);
  const steps: [TestUser, string, Json][] = [
    [
      member,
      "accept",
      {
        commitment: inviteCommitment(id, vaultId, member.identityPublicKey, nI),
      },
    ],
    [owner, "respond", { nonce: b64(randomBytes(32)) }],
    [member, "reveal", { nonce: b64(nI) }],
  ];
  for (const [user, step, body] of steps) {
    const res = await api("POST", `/invites/${id}/${step}`, {
      token: user.token,
      body,
    });
    if (res.status !== 200)
      throw new Error(`${step}: ${res.status} ${JSON.stringify(res.body)}`);
  }
  const grant = await api(
    "POST",
    `/vaults/${vaultId}/members/${member.id}/grant`,
    {
      token: owner.token,
      proof: owner.proof,
      body: {
        inviteId: id,
        grant: vaultGrant(member.id, owner.id, 1),
        memberPin: sealed(94),
      },
    },
  );
  if (grant.status !== 200)
    throw new Error(`grant: ${grant.status} ${JSON.stringify(grant.body)}`);
  return id;
}
