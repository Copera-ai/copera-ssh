import {
  type Actor,
  type ActorKeys,
  type Api,
  type Check,
  type EventStream,
  itemBlob,
  type Json,
  type Reply,
  // biome-ignore lint/correctness/useImportExtensions: Node runs these files with type stripping, which needs the real extension.
} from "./http.ts";

export interface RotationContext {
  api: Api;
  check: Check;
  A: Actor;
  B: Actor;
  keysA: ActorKeys;
  sharedVaultId: string;
  /** Items as B last pulled them. */
  seen: Map<string, Json>;
  i1: string;
  streamB: EventStream;
  keep: <T extends string>(value: T) => T;
  liveBlobs: Map<string, string>;
  vaultGrant: (userId: string, granterId: string, keyVersion: number) => Json;
  put: (
    user: Actor,
    id: string,
    baseRev: number,
    keyVersion?: number,
  ) => Promise<Reply>;
}

/** A rotates removing B: completeness rejections first, then the real one. */
export async function rotationSteps(ctx: RotationContext): Promise<void> {
  const {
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
  } = ctx;
  // --- Rotation ------------------------------------------------------------
  check.step("A rotates removing B (rejections first)");
  const live = [...seen.values()].filter((item) => !item.deleted);
  const currentRevs = new Map(
    live.map((item) => [item.id as string, item.rev as number]),
  );
  const resealed = () =>
    live.map((item) => ({
      id: item.id as string,
      baseRev: currentRevs.get(item.id as string)!,
      blob: itemBlob(),
    }));
  const rotateBody = (patch: Json = {}) => ({
    fromKeyVersion: 1,
    keyVersion: 2,
    removeUserIds: [B.id],
    grants: [vaultGrant(A.id, A.id, 2)],
    items: resealed(),
    ...patch,
  });
  const rotate = (body: Json, proof: string | null = keysA.proof) =>
    api("POST", `/vaults/${sharedVaultId}/rotate`, {
      token: A.token,
      proof: proof ?? undefined,
      body,
    });
  check.status(
    await rotate(rotateBody(), null),
    403,
    "rotate without proof",
    "INVALID_KEY_PROOF",
  );
  check.status(
    await rotate(rotateBody({ items: resealed().slice(1) })),
    409,
    "rotation missing an item",
    "ROTATION_MISMATCH",
  );
  check.status(
    await rotate(rotateBody({ removeUserIds: [] })),
    409,
    "rotation missing B's grant",
    "ROTATION_MISMATCH",
  );
  const wrongFrom = check.status(
    await rotate(
      rotateBody({
        fromKeyVersion: 2,
        keyVersion: 3,
        grants: [vaultGrant(A.id, A.id, 3)],
      }),
    ),
    409,
    "rotation from the wrong keyVersion",
    "KEY_VERSION_MISMATCH",
  );
  check.that(
    wrongFrom.keyVersion === 1,
    "mismatch reports the current keyVersion",
  );
  const items = resealed();
  const rotated = check.status(
    await rotate(rotateBody({ items })),
    200,
    "rotation",
  );
  check.that(rotated.keyVersion === 2, "keyVersion is 2");
  for (const item of items)
    liveBlobs.set(`${sharedVaultId}/${item.id}`, keep(item.blob));

  check.step("B lost access; stale keyVersion rejected");
  check.status(
    await api("GET", `/vaults/${sharedVaultId}`, { token: B.token }),
    404,
    "B reads the vault",
  );
  check.status(
    await api("GET", `/vaults/${sharedVaultId}/changes?cursor=0`, {
      token: B.token,
    }),
    404,
    "B reads changes",
  );
  const i1Rev = currentRevs.get(i1)! + 1;
  const oldKey = check.status(
    await put(A, i1, i1Rev, 1),
    409,
    "write under keyVersion 1",
    "KEY_VERSION_MISMATCH",
  );
  check.that(oldKey.keyVersion === 2, "reports keyVersion 2");
  check.status(await put(A, i1, i1Rev, 2), 200, "write under keyVersion 2");
  await streamB.waitFor(
    (e) => e.name === "membership" && e.data.reason === "rotated",
  );
  await streamB.close();
}
