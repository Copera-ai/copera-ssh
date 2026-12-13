import { describe, expect, it } from "vitest";

import { cutPage } from "./items.paging.js";

const docs = (...seqs: number[]) => seqs.map((seq, i) => ({ seq, i }));

describe("cutPage", () => {
  it("returns everything with the latest cursor when it fits", () => {
    expect(cutPage(docs(3, 4), 5, 2, 9)).toEqual({
      kind: "page",
      page: docs(3, 4),
      cursor: 9,
      hasMore: false,
    });
  });

  it("keeps the cursor when nothing changed", () => {
    expect(cutPage([], 5, 7, 7)).toMatchObject({ cursor: 7, hasMore: false });
  });

  it("cuts at a seq boundary", () => {
    const cut = cutPage(docs(1, 2, 3, 4), 3, 0, 4);
    expect(cut).toMatchObject({ kind: "page", cursor: 3, hasMore: true });
    if (cut.kind === "page")
      expect(cut.page.map((d) => d.seq)).toEqual([1, 2, 3]);
  });

  it("never splits a seq across pages", () => {
    const cut = cutPage(docs(1, 2, 2, 2), 3, 0, 2);
    expect(cut).toMatchObject({ kind: "page", cursor: 1, hasMore: true });
    if (cut.kind === "page") expect(cut.page.map((d) => d.seq)).toEqual([1]);
  });

  it("asks for the whole seq when one seq exceeds the page", () => {
    expect(cutPage(docs(5, 5, 5, 5), 3, 4, 5)).toEqual({
      kind: "whole-seq",
      seq: 5,
    });
  });
});
