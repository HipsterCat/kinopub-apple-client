import assert from "node:assert/strict";
import { beforeEach, test } from "node:test";
import { d1 } from "./d1.testing.js";
import { ensureSchema, resetSchemaForTests } from "./kinopoisk.js";
import { findCode, handleEmail, messageText, waitForMailCode } from "./kinopubmail.js";

beforeEach(() => resetSchemaForTests());

const b64 = (text) => Buffer.from(text, "utf8").toString("base64");
const RAW = [
  "From: Кинопаб <noreply@kino.pub>",
  "To: kinopub@piratic.watch",
  "Subject: Код входа",
  'Content-Type: multipart/alternative; boundary="XX"',
  "",
  "--XX",
  "Content-Type: text/plain; charset=utf-8",
  "Content-Transfer-Encoding: base64",
  "",
  b64("Здравствуйте! Ваш код для входа: 482913. Он действует 10 минут. © 2026"),
  "--XX",
  "Content-Type: text/html; charset=utf-8",
  "Content-Transfer-Encoding: quoted-printable",
  "",
  "<p>=D0=9A=D0=BE=D0=B4: <b>482913</b></p>",
  "--XX--",
  "",
].join("\r\n");

test("text of a multipart message: base64 and quoted-printable parts", () => {
  const text = messageText(RAW);
  assert.match(text, /Ваш код для входа: 482913/);
  assert.match(text, /Код: 482913/);
});

test("the code: next to «код», not a year", () => {
  assert.equal(findCode("Ваш код для входа: 482913. © 2026"), "482913");
  assert.equal(findCode("Code 7731"), "7731");
  assert.equal(findCode("Добро пожаловать в 2026 году"), null);
  assert.equal(findCode("Your one-time password\n\n  559812  \n"), "559812");
});

function message(raw, from = "noreply@kino.pub") {
  const forwarded = [];
  return { from, raw: new Blob([raw]).stream(), forward: async (to) => forwarded.push(to), forwarded };
}

test("a kino.pub message: forwarded, its code kept for the sign-in", async () => {
  const db = d1();
  await ensureSchema(db);
  const env = { CATALOG: db, KINOPUB_MAIL_FORWARD: "me@example.com" };
  const since = new Date(Date.now() - 1000).toISOString();
  const mail = message(RAW);
  assert.deepEqual(await handleEmail(mail, env), { stored: true });
  assert.deepEqual(mail.forwarded, ["me@example.com"]);
  assert.equal(await waitForMailCode(db, since, { pause: async () => {} }), "482913");
  assert.equal(await waitForMailCode(db, since, { timeoutMs: 8, every: 4, pause: async () => {} }), null, "used once");
});

test("other senders are forwarded only", async () => {
  const db = d1();
  await ensureSchema(db);
  const mail = message("From: shop@example.com\r\n\r\nВаш код 1234", "shop@example.com");
  assert.deepEqual(await handleEmail(mail, { CATALOG: db, KINOPUB_MAIL_FORWARD: "me@example.com" }), { stored: false });
  assert.equal(mail.forwarded.length, 1);
});
