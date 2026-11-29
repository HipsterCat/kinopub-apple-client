import assert from "node:assert/strict";
import { test } from "node:test";
import { ruCheck, ruFetch, ruProxies } from "./ruproxy.js";

/** A stand-in for tunnelfetch's Client: records which proxy and URL, answers or fails. */
function fakeClients(log, answer = () => new Response("ok", { status: 200 })) {
  return async (proxy) => ({
    fetch: async (url, init) => {
      log.push(`${proxy} ${init?.method || "GET"} ${url}`);
      const response = await answer(proxy, url);
      response.tunnelfetch = { tls: { version: "1.2" } };
      return response;
    },
    close: async () => { log.push(`close ${proxy}`); },
  });
}

test("tunnel: the site through the proxy, whole body read, the client closed", async () => {
  const log = [];
  const env = { RU_PROXY: "http://user:pa%40ss@1.2.3.4:8080" };
  const response = await ruFetch(env, "https://tvoe.live/p/fonari", { clientFor: fakeClients(log) });
  assert.equal(await response.text(), "ok");
  assert.deepEqual(log, ["http://user:pa%40ss@1.2.3.4:8080 GET https://tvoe.live/p/fonari",
                         "close http://user:pa%40ss@1.2.3.4:8080"]);
});

test("tunnel: only Russian hosts we named; no proxy is an error", async () => {
  const env = { RU_PROXY: "http://u:p@1.2.3.4:8080" };
  await assert.rejects(ruFetch(env, "https://example.com/", { clientFor: fakeClients([]) }), /host not allowed/);
  await assert.rejects(ruFetch({}, "https://tvoe.live/"), /RU_PROXY/);
});

test("a dead first proxy falls to the next; errors name host:port, never the login", async () => {
  const log = [];
  const env = { RU_PROXY: "http://u:secret@9.9.9.9:1, socks5://ab:cd@1.2.3.4:1080" };
  const answer = (proxy) => {
    if (proxy.includes("9.9.9.9")) throw new Error("connect refused");
    return new Response("ok");
  };
  const response = await ruFetch(env, "https://api.tvoe.live/movies?limit=1", { clientFor: fakeClients(log, answer) });
  assert.equal(await response.text(), "ok");
  assert.equal(log.filter((l) => l.startsWith("close")).length, 2);
  const bad = { RU_PROXY: "http://u:secret@9.9.9.9:1" };
  await assert.rejects(ruFetch(bad, "https://tvoe.live/", { clientFor: fakeClients([], answer) }),
                       (error) => /http 9\.9\.9\.9:1: connect refused/.test(error.message) && !/secret/.test(error.message));
});

test("RU_PROXY as the proxy shop writes it: host:port:user:pass and the kind after it", () => {
  assert.deepEqual(ruProxies({ RU_PROXY: "1.2.3.4:62690:us:pw http 1.2.3.4:62691:us:pw socks" }),
                   ["http://us:pw@1.2.3.4:62690", "socks5://us:pw@1.2.3.4:62691"]);
  assert.deepEqual(ruProxies({ RU_PROXY: "socks5://a:b@h:1,http://a:b@h:2" }), ["socks5://a:b@h:1", "http://a:b@h:2"]);
  assert.deepEqual(ruProxies({ RU_PROXY: "1.2.3.4:80:u:p" }), ["http://u:p@1.2.3.4:80"]);
});

test("check: each proxy to a neutral site, tvoe and its API, host and port only", async () => {
  const log = [];
  const rows = await ruCheck({ RU_PROXY: "http://secret:pw@1.2.3.4:8080" }, { clientFor: fakeClients(log) });
  assert.equal(rows.length, 1);
  assert.equal(rows[0].proxy, "http 1.2.3.4:8080");
  assert.equal(rows[0].neutral.body, "ok");
  assert.equal(rows[0].tvoe.status, 200);
  assert.equal(rows[0].api.tls.version, "1.2");
  assert.ok(log.some((l) => l.endsWith("https://api.tvoe.live/movies?limit=1")));
  assert.doesNotMatch(JSON.stringify(rows), /secret|pw/);
});
