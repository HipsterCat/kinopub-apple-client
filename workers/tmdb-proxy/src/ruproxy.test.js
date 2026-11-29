import assert from "node:assert/strict";
import { test } from "node:test";
import { parseResponse, ruCheck, ruFetch, ruProxies } from "./ruproxy.js";

const enc = (s) => new TextEncoder().encode(s);

test("raw HTTP/1.1: chunked body joined, headers kept", async () => {
  const response = parseResponse(enc("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n6\r\n world\r\n0\r\n\r\n"));
  assert.equal(response.status, 200);
  assert.equal(response.headers.get("content-type"), "text/html");
  assert.equal(await response.text(), "hello world");
});

/** A fake socket pair: the proxy answers CONNECT, then the "TLS" side answers the request. */
function fakeConnect(log, connectAnswer = "HTTP/1.1 200 Connection established\r\n\r\n") {
  const stream = (answers) => {
    let queue = [];
    const readable = new ReadableStream({ pull(controller) {
      if (queue.length) controller.enqueue(queue.shift()); else if (answers.done) controller.close();
      else return new Promise((r) => { answers.wake = () => { r(); }; }).then(() => this.pull(controller));
    } });
    const writable = new WritableStream({ write(chunk) {
      log.push(new TextDecoder().decode(chunk));
      const reply = answers.next();
      if (reply) { queue.push(enc(reply)); answers.done = answers.closeAfter; answers.wake?.(); }
    } });
    return { readable, writable };
  };
  return (address, options) => {
    log.push(`connect ${address.hostname}:${address.port} ${options.secureTransport}`);
    const plain = stream({ next: () => connectAnswer, closeAfter: false });
    return {
      ...plain,
      close: async () => {},
      startTls: ({ expectedServerHostname }) => {
        log.push(`tls ${expectedServerHostname}`);
        return { ...stream({ next: () => "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok", closeAfter: true }), close: async () => {} };
      },
    };
  };
}

test("tunnel: CONNECT with the proxy's login, then TLS to the site and one request", async () => {
  const log = [];
  const env = { RU_PROXY: "http://user:pa%40ss@1.2.3.4:8080" };
  const response = await ruFetch(env, "https://tvoe.live/p/fonari", { connect: fakeConnect(log) });
  assert.equal(await response.text(), "ok");
  assert.equal(log[0], "connect 1.2.3.4:8080 starttls");
  assert.match(log[1], /^CONNECT tvoe\.live:443 HTTP\/1\.1/);
  assert.match(log[1], new RegExp(`Proxy-Authorization: Basic ${btoa("user:pa@ss")}`));
  assert.equal(log[2], "tls tvoe.live");
  assert.match(log[3], /^GET \/p\/fonari HTTP\/1\.1\r\nHost: tvoe\.live/);
});

test("tunnel: only Russian hosts we named; a refused CONNECT is an error", async () => {
  const env = { RU_PROXY: "http://u:p@1.2.3.4:8080" };
  await assert.rejects(ruFetch(env, "https://example.com/"), /host not allowed/);
  await assert.rejects(ruFetch(env, "https://tvoe.live/", { connect: fakeConnect([], "HTTP/1.1 407 Auth\r\n\r\n") }), /CONNECT 407/);
  await assert.rejects(ruFetch({}, "https://tvoe.live/"), /RU_PROXY/);
});

test("SOCKS5: user/password auth, the site by name, then TLS; a dead first proxy falls to the next", async () => {
  const log = [];
  const replies = [[5, 2], [1, 0], [5, 0, 0, 1, 0, 0, 0, 0, 0, 0]];
  const socksConnect = (address, options) => {
    if (address.port === 1) throw new Error("refused");
    log.push(`connect ${address.hostname}:${address.port}`);
    let wake;
    const queue = [];
    const readable = new ReadableStream({ async pull(c) {
      while (!queue.length) await new Promise((r) => { wake = r; });
      c.enqueue(queue.shift());
    } });
    const writable = new WritableStream({ write(chunk) {
      log.push([...chunk].join(","));
      const next = replies.shift();
      if (next) { queue.push(new Uint8Array(next)); wake?.(); }
    } });
    return { readable, writable, close: async () => {},
      startTls: () => {
        log.push("tls");
        let sent = false;
        return { close: async () => {},
          writable: new WritableStream({ write() {} }),
          readable: new ReadableStream({ pull(c) {
            if (!sent) { sent = true; c.enqueue(enc("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok")); } else c.close();
          } }) };
      } };
  };
  const env = { RU_PROXY: "http://u:p@9.9.9.9:1, socks5://ab:cd@1.2.3.4:1080" };
  const response = await ruFetch(env, "https://tvoe.live/p/fonari", { connect: socksConnect });
  assert.equal(await response.text(), "ok");
  assert.equal(log[0], "connect 1.2.3.4:1080");
  assert.equal(log[1], "5,2,0,2");
  assert.equal(log[2], "1,2,97,98,2,99,100");
  assert.ok(log[3].startsWith("5,1,0,3,9,"));
  assert.equal(log[4], "tls");
});

test("RU_PROXY as the proxy shop writes it: host:port:user:pass and the kind after it", () => {
  assert.deepEqual(ruProxies({ RU_PROXY: "1.2.3.4:62690:us:pw http 1.2.3.4:62691:us:pw socks" }),
                   ["http://us:pw@1.2.3.4:62690", "socks5://us:pw@1.2.3.4:62691"]);
  assert.deepEqual(ruProxies({ RU_PROXY: "socks5://a:b@h:1,http://a:b@h:2" }), ["socks5://a:b@h:1", "http://a:b@h:2"]);
  assert.deepEqual(ruProxies({ RU_PROXY: "1.2.3.4:80:u:p" }), ["http://u:p@1.2.3.4:80"]);
});

test("check: each proxy to a neutral site and to tvoe, host and port only", async () => {
  const log = [];
  const rows = await ruCheck({ RU_PROXY: "http://secret:pw@1.2.3.4:8080" }, { connect: fakeConnect(log) });
  assert.equal(rows.length, 1);
  assert.equal(rows[0].proxy, "http 1.2.3.4:8080");
  assert.equal(rows[0].neutral.body, "ok");
  assert.equal(rows[0].tvoe.status, 200);
  assert.ok(log.includes("tls ifconfig.me") && log.includes("tls tvoe.live"));
  assert.ok(log.some((l) => l.startsWith("CONNECT ifconfig.me:80 ")));
  assert.doesNotMatch(JSON.stringify(rows), /secret|pw/);
});
