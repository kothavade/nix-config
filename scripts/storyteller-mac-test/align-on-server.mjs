// Imports the test book into a new server, aligns it, and downloads the result.
import { randomUUID } from "node:crypto"
import { writeFileSync } from "node:fs"
import { DatabaseSync } from "node:sqlite"
import { setTimeout } from "node:timers/promises"

const [origin, work, device, model] = process.argv.slice(2)

// An account and a session, in place of the form that a new server shows.
const db = new DatabaseSync(`${work}/data/storyteller.db`, { timeout: 10_000 })
db.function("uuid", () => randomUUID())
const permissions = db
  .prepare("PRAGMA table_info(user_permission)")
  .all()
  .map((column) => column.name)
  .filter((name) => !["id", "uuid", "created_at", "updated_at"].includes(name))
const permission = randomUUID()
db.prepare(
  `INSERT INTO user_permission (uuid, ${permissions.join()}) VALUES (?, ${permissions.map(() => 1).join()})`,
).run(permission)
const user = randomUUID()
db.prepare(
  "INSERT INTO user (id, username, name, email, user_permission_uuid) VALUES (?, 'test', 'Test', 'test@example.com', ?)",
).run(user, permission)
const token = randomUUID()
db.prepare(
  "INSERT INTO session (user_id, session_token, expires) VALUES (?, ?, ?)",
).run(user, token, new Date(Date.now() + 86_400_000).toISOString())
db.close()

async function api(path, body) {
  const response = await fetch(`${origin}/api/v2${path}`, {
    headers: {
      Authorization: `Bearer ${token}`,
      "Content-Type": "application/json",
    },
    ...(body && { method: "POST", body: JSON.stringify(body) }),
  })
  if (!response.ok) {
    throw new Error(`${path}: ${response.status} ${await response.text()}`)
  }
  return response
}

const book = await (
  await api("/books", {
    paths: [`${work}/in/book/test.epub`, `${work}/in/book/one.wav`],
    importMode: "copy",
  })
).json()
console.log("Imported", { ebook: !!book.ebook, audiobook: !!book.audiobook })

await api(`/books/${book.uuid}/process`, {
  config: {
    ctcDevice: device,
    language: "en-US",
    ...(model && { ctcModel: model }),
  },
})

let last
for (let i = 0; i < 600; i++) {
  const { readaloud } = await (await api(`/books/${book.uuid}`)).json()
  const state = `${readaloud?.status} ${readaloud?.currentStage ?? ""}`
  if (state !== last) console.log((last = state))
  if (readaloud?.status === "ALIGNED") {
    const file = await api(`/books/${book.uuid}/files?format=readaloud`)
    writeFileSync(`${work}/server.epub`, await file.bytes())
    process.exit()
  }
  if (["ERROR", "STOPPED"].includes(readaloud?.status)) break
  await setTimeout(2000)
}
console.error("Not aligned:", last)
process.exit(1)
