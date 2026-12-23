# Smoke run

`CoperaSSH.Smoke` runs the real API client, account session and sync engine against a Copera, as one member with two devices.
It is a tool for the people who work on the app: it is not shipped, and CI only builds it and tests it against a server in the
same process.

```sh
dotnet run --project windows/tests/tools/CoperaSSH.Smoke -- --origin dev --data <new folder>
```

`--origin` is `dev`, `production` (it asks before going on) or a server on this computer. Run it in a terminal of your own:
it refuses to run redirected, because it asks for a recovery key, or shows a new one.

What you do:

1. Sign in in the browser, twice: once for each device, with the **same member and workspace**. `--show-link` prints the link
   instead, for another browser on this computer.
2. A member without keys: keep the recovery key it shows, and type the groups it asks for. **Those keys are the real ones of
   that member and stay after the run.** A member with keys: paste their recovery key.

What it does: registers the device, makes a shared vault named `Smoke test …` with fictitious items, edits, deletes (also an
item that never existed, `baseRev` 0), pairs the second device, checks that both have the same items, waits for an event,
rotates the keys, then deletes the vault and signs both devices out. That end also runs after a failure or one Ctrl+C.

- It changes no vault of yours, but the sync engine is the real one: as the app does, it finishes pending rotations and grants
  of every vault the member manages. A member made for the test avoids that.
- What an interrupted run left is deleted by the next one with the same `--data`.
- On Windows the tokens and keys are kept as in the app (DPAPI, TPM), inside `--data`, until the sign-out. Elsewhere they
  stay in memory, and an interrupted run leaves its devices in the account's list: remove them there.
- It prints steps, and for a refused call the route without ids, the status and the code. Exit code: 0 passed, 1 failed, 2 not
  run.
