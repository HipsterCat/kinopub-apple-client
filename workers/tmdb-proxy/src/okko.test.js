import assert from "node:assert/strict";
import { test } from "node:test";
import { fromCard, okkoAlias } from "./okko.js";

test("alias from Kinopoisk's Okko link", () => {
  assert.deepEqual(okkoAlias("https://okko.tv/serial/metod-frejjda?utm_medium=referral"), { type: "SERIAL", alias: "metod-frejjda" });
  assert.deepEqual(okkoAlias("https://okko.tv/movie/oppenheimer"), { type: "MOVIE", alias: "oppenheimer" });
  assert.equal(okkoAlias("https://www.ivi.ru/watch/x"), null);
});

// Shape measured through the RU proxy, 2026-11-29 (trimmed).
test("card: the title's own element, not its collections", () => {
  const body = { status: 0, element: { id: "f843", alias: "metod-frejjda", name: "Метод Фрейда", type: "SERIAL",
    averageRating: 7.3, imdbRating: 6.1, inSubscription: true, contentState: { purchaseRequiredStates: ["SVOD"] },
    collections: { items: [{ element: { alias: "russian_tvseries", averageRating: 9.2, type: "COLLECTION" } }] },
    reviews: [{ id: "462715", author: "Нина", date: 1764720000000, verdict: "Охлобыстин-звезда сериала", text: "Посмотрела…",
                reviewType: "CRITIC_REVIEW", authorRating: 8, likes: 19, dislikes: 0 }] } };
  const card = fromCard(body, { alias: "metod-frejjda", type: "SERIAL" });
  assert.equal(card.score, 7.3);
  assert.equal(card.imdb, 6.1);
  assert.equal(card.url, "https://okko.tv/serial/metod-frejjda");
  assert.deepEqual(card.paid, ["SVOD"]);
  assert.equal(card.reviews[0].rating, 8);
  assert.equal(card.reviews[0].date, "2025-12-03T00:00:00.000Z");
});
