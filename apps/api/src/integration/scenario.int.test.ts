import { Types } from "mongoose";
import { afterAll, beforeAll, expect, it } from "vitest";

import {
  PLAINTEXT_MARKERS,
  runScenario,
  type ScenarioResult,
} from "../scenario/scenario.js";
import { describeIntegration, type Harness, startApi } from "./harness.js";

/** Every value of a document as text: strings as is, binaries as raw bytes too. */
function textsOf(value: unknown, out: string[] = []): string[] {
  if (value === null || value === undefined) return out;
  if (typeof value === "string") out.push(value);
  else if (Buffer.isBuffer(value))
    out.push(value.toString("latin1"), value.toString("base64url"));
  else if (
    typeof value === "object" &&
    "buffer" in value &&
    (value as { _bsontype?: string })._bsontype === "Binary"
  ) {
    const bytes = Buffer.from(
      (value as unknown as { value: () => Uint8Array }).value(),
    );
    out.push(bytes.toString("latin1"), bytes.toString("base64url"));
  } else if (Array.isArray(value)) for (const v of value) textsOf(v, out);
  else if (
    typeof value === "object" &&
    !(value instanceof Date) &&
    !("_bsontype" in value)
  ) {
    for (const v of Object.values(value)) textsOf(v, out);
  }
  return out;
}

const ITEM_FIELDS = [
  "_id",
  "vaultId",
  "itemId",
  "rev",
  "seq",
  "keyVersion",
  "blob",
  "deleted",
  "updatedAt",
  "__v",
];

describeIntegration("two-user scenario (docs/plan.md Phase 3)", () => {
  let api: Harness;
  let result: ScenarioResult;

  beforeAll(async () => {
    api = await startApi();
    result = await runScenario(api.baseUrl, { refreshGraceMs: 1000 });
  });

  afterAll(async () => {
    await api?.close();
  });

  it("ran end to end", () => {
    expect(result.users).toHaveLength(2);
    expect(
      result.sseEvents.some(
        (e) => e.name === "vault" && e.data.vaultId === result.sharedVaultId,
      ),
    ).toBe(true);
  });

  it("stores no plaintext marker and no password anywhere", async () => {
    const collections = await api.db.listCollections().toArray();
    expect(collections.length).toBeGreaterThan(5);
    for (const { name } of collections) {
      const docs = await api.db.collection(name).find().toArray();
      const texts = textsOf(docs).join("\n");
      for (const marker of [...PLAINTEXT_MARKERS, "correct horse battery"]) {
        expect(texts.includes(marker), `${marker} in ${name}`).toBe(false);
      }
    }
  });

  it("stores exactly the item bytes it was given and no derived fields", async () => {
    const vaultIds = [result.sharedVaultId, result.personalVaultId].map(
      (id) => new Types.ObjectId(id),
    );
    const items = await api.db
      .collection("items")
      .find({ vaultId: { $in: vaultIds } })
      .toArray();
    expect(items.length).toBeGreaterThan(0);
    for (const item of items) {
      expect(Object.keys(item).every((key) => ITEM_FIELDS.includes(key))).toBe(
        true,
      );
      const key = `${item.vaultId.toString()}/${item.itemId as string}`;
      if (item.deleted) {
        expect(item.blob).toBeNull();
        expect(result.liveBlobs.has(key)).toBe(false);
      } else {
        const stored = Buffer.from(item.blob.value()).toString("base64url");
        expect(stored).toBe(result.liveBlobs.get(key));
      }
    }
    const live = items.filter((item) => !item.deleted).length;
    expect(live).toBe(result.liveBlobs.size);
  });

  it("stores key material verbatim", async () => {
    const userIds = result.users.map((u) => new Types.ObjectId(u.id));
    const bundles = await api.db
      .collection("key_bundles")
      .find({ userId: { $in: userIds } })
      .toArray();
    expect(bundles).toHaveLength(2);
    for (const bundle of bundles) {
      for (const field of [
        "identityPublicKey",
        "identityPrivateWrap",
        "recoveryWrap",
        "ownerProofHash",
      ]) {
        expect(result.sentValues.has(bundle[field] as string), field).toBe(
          true,
        );
      }
    }
    const members = await api.db
      .collection("vault_members")
      .find({ userId: { $in: userIds } })
      .toArray();
    for (const member of members) {
      expect(result.sentValues.has(member.grant.wrap as string)).toBe(true);
      if (member.memberPin)
        expect(result.sentValues.has(member.memberPin as string)).toBe(true);
    }
  });
});
