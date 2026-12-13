import { describe, expect, it, vi } from 'vitest';

import { httpError, session } from '../test/fixtures';
import { createRefresher } from './refresh';

const noWait = () => Promise.resolve();

describe('createRefresher', () => {
  it('runs one refresh for concurrent callers (single flight)', async () => {
    let release: () => void = () => {};
    const post = vi.fn(
      () =>
        new Promise<ReturnType<typeof session>>((resolve) => {
          release = () => resolve(session(2));
        }),
    );
    const onSession = vi.fn();
    const refresh = createRefresher({
      post,
      onSession,
      latestRefreshToken: async () => null,
      wait: noWait,
    });

    const calls = [
      refresh('refresh-1'),
      refresh('refresh-1'),
      refresh('refresh-1'),
    ];
    release();
    expect(await Promise.all(calls)).toEqual([
      'access-2',
      'access-2',
      'access-2',
    ]);
    expect(post).toHaveBeenCalledTimes(1);
    expect(onSession).toHaveBeenCalledTimes(1);

    // Once settled, the next refresh goes to the server again.
    post.mockResolvedValueOnce(session(3));
    expect(await refresh('refresh-2')).toBe('access-3');
    expect(post).toHaveBeenCalledTimes(2);
  });

  it('retries a REFRESH_RACE with the token another tab stored', async () => {
    const post = vi
      .fn()
      .mockRejectedValueOnce(httpError(409, 'REFRESH_RACE'))
      .mockResolvedValueOnce(session(5));
    const latest = vi
      .fn()
      .mockResolvedValueOnce('refresh-1') // not written yet
      .mockResolvedValueOnce('refresh-4');
    const onSession = vi.fn();
    const refresh = createRefresher({
      post,
      onSession,
      latestRefreshToken: latest,
      wait: noWait,
    });

    expect(await refresh('refresh-1')).toBe('access-5');
    expect(post).toHaveBeenNthCalledWith(1, 'refresh-1');
    expect(post).toHaveBeenNthCalledWith(2, 'refresh-4');
    expect(onSession).toHaveBeenCalledWith(session(5));
  });

  it('gives up on a REFRESH_RACE when no newer token shows up', async () => {
    const race = httpError(409, 'REFRESH_RACE');
    const post = vi.fn().mockRejectedValue(race);
    const latest = vi.fn().mockResolvedValue('refresh-1');
    const refresh = createRefresher({
      post,
      onSession: vi.fn(),
      latestRefreshToken: latest,
      wait: noWait,
    });

    await expect(refresh('refresh-1')).rejects.toBe(race);
    expect(post).toHaveBeenCalledTimes(1);
    expect(latest).toHaveBeenCalledTimes(3);
  });

  it('does not retry other failures', async () => {
    for (const error of [
      httpError(401, 'INVALID_SESSION'),
      httpError(409, 'EMAIL_TAKEN'),
    ]) {
      const post = vi.fn().mockRejectedValue(error);
      const latest = vi.fn().mockResolvedValue('refresh-9');
      const refresh = createRefresher({
        post,
        onSession: vi.fn(),
        latestRefreshToken: latest,
        wait: noWait,
      });
      await expect(refresh('refresh-1')).rejects.toBe(error);
      expect(post).toHaveBeenCalledTimes(1);
      expect(latest).not.toHaveBeenCalled();
    }
  });
});
