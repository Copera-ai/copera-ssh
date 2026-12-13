import mongoose from "mongoose";

/** Drops the run's random database after the integration suite. */
export async function teardown(): Promise<void> {
  const uri = process.env.MONGODB_URI_TEST;
  if (!uri) return;
  const dbName = process.env.TERMIO_TEST_DB;
  if (!dbName?.startsWith("termio_test_")) return;
  const connection = await mongoose
    .createConnection(uri, { dbName })
    .asPromise();
  await connection.dropDatabase();
  await connection.close();
}
