/**
 * One page of the changes feed (Drive's cursor model). `docs` are sorted by
 * seq and hold at most `limit + 1` entries with `seq > cursor`. One write can
 * stamp the same seq on many items (batch, rotation), so a page never splits
 * a seq: the returned cursor is always a fully delivered seq.
 */
export type PageCut<T> =
  | { kind: "page"; page: T[]; cursor: number; hasMore: boolean }
  /** A single seq larger than the page: fetch that seq in full. */
  | { kind: "whole-seq"; seq: number };

export function cutPage<T extends { seq: number }>(
  docs: T[],
  limit: number,
  cursor: number,
  latest: number,
): PageCut<T> {
  if (docs.length <= limit) {
    return {
      kind: "page",
      page: docs,
      cursor: Math.max(cursor, latest),
      hasMore: false,
    };
  }
  let page = docs.slice(0, limit);
  const lastSeq = page[page.length - 1]!.seq;
  if (docs[limit]!.seq === lastSeq) {
    page = page.filter((d) => d.seq !== lastSeq);
    if (page.length === 0) return { kind: "whole-seq", seq: lastSeq };
  }
  const pageCursor = page[page.length - 1]!.seq;
  return {
    kind: "page",
    page,
    cursor: pageCursor,
    hasMore: pageCursor < latest,
  };
}
