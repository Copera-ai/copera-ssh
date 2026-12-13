/**
 * `pnpm -F @termio/api run scenario`: runs the two-user scenario against a
 * running API (API_URL, default http://127.0.0.1:3000). The server needs
 * REGISTRATION_MODE=open; set REFRESH_GRACE_MS to the server's value.
 */
// biome-ignore lint/correctness/useImportExtensions: Node runs these files with type stripping, which needs the real extension.
import { runScenario } from "./scenario.ts";

const baseUrl = process.env.API_URL ?? "http://127.0.0.1:3000";
const graceMs = Number(process.env.REFRESH_GRACE_MS ?? 30_000);

runScenario(baseUrl, {
  refreshGraceMs: graceMs,
  log: (line) => process.stdout.write(`${line}\n`),
}).catch((error: unknown) => {
  process.stderr.write(
    `${error instanceof Error ? error.message : String(error)}\n`,
  );
  process.exit(1);
});
