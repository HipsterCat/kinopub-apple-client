// Tests only: D1 over node:sqlite, loaded with schema/card2.sql.
import { readFileSync } from "node:fs";
import { DatabaseSync } from "node:sqlite";

/** D1's surface over node:sqlite: prepare/bind/run/first/all and batch. */
export function d1() {
  const sqlite = new DatabaseSync(":memory:");
  sqlite.exec(readFileSync(new URL("../schema/card2.sql", import.meta.url), "utf8"));
  const statement = (sql, params = []) => ({
    sql, params,
    bind: (...values) => statement(sql, values),
    async run() { sqlite.prepare(sql).run(...params); return { success: true }; },
    async first() { return sqlite.prepare(sql).get(...params) ?? null; },
    async all() { return { results: sqlite.prepare(sql).all(...params) }; },
  });
  return {
    sqlite,
    prepare: (sql) => statement(sql),
    async batch(list) {
      sqlite.exec("BEGIN");
      try {
        const out = [];
        for (const item of list) {
          const prepared = sqlite.prepare(item.sql);
          out.push(/^\s*select/i.test(item.sql)
            ? { results: prepared.all(...item.params) }
            : (prepared.run(...item.params), { success: true }));
        }
        sqlite.exec("COMMIT");
        return out;
      } catch (error) {
        sqlite.exec("ROLLBACK");
        throw error;
      }
    },
  };
}

