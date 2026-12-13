/**
 * Creates an account when registration is closed. The password is read from
 * stdin (hidden on a terminal, or one line from a pipe), never from argv:
 *
 *   pnpm -F @termio/api run create-user -- --email a@b.c --name "A B"
 */
import "reflect-metadata";

import { createInterface } from "node:readline";
import { parseArgs } from "node:util";

import { displayNameSchema, emailSchema, passwordSchema } from "@termio/common";
import { ZodError, z } from "zod";

import { connectMongo, disconnectMongo } from "../infra/mongoose.js";
import { AuthService } from "../modules/auth/auth.service.js";

function readPassword(prompt: string): Promise<string> {
  return new Promise((resolve) => {
    const tty = process.stdin.isTTY === true;
    const rl = createInterface({
      input: process.stdin,
      output: process.stdout,
      terminal: tty,
    });
    if (tty) {
      process.stdout.write(prompt);
      // Swallow echo: print nothing for typed characters.
      (
        rl as unknown as { _writeToOutput: (s: string) => void }
      )._writeToOutput = () => {};
    }
    rl.once("line", (line) => {
      rl.close();
      if (tty) process.stdout.write("\n");
      resolve(line);
    });
  });
}

async function main(): Promise<void> {
  const { values } = parseArgs({
    // pnpm forwards the `--` separator itself.
    args: process.argv.slice(2).filter((arg) => arg !== "--"),
    options: { email: { type: "string" }, name: { type: "string" } },
    strict: true,
  });
  const email = emailSchema.parse(values.email ?? "");
  const name = displayNameSchema.parse(values.name ?? "");
  const password = passwordSchema.parse(await readPassword("Password: "));
  if (process.stdin.isTTY) {
    const again = await readPassword("Repeat password: ");
    if (again !== password) throw new Error("Passwords do not match");
  }
  await connectMongo();
  try {
    const user = await AuthService.createUser({ email, name, password });
    process.stdout.write(
      `Created user ${user._id.toString()} <${user.email}>\n`,
    );
  } finally {
    await disconnectMongo();
  }
}

main().catch((error: unknown) => {
  process.stderr.write(
    `${error instanceof ZodError ? z.prettifyError(error) : error instanceof Error ? error.message : String(error)}\n`,
  );
  process.exit(1);
});
