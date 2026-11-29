import assert from "node:assert/strict";
import { test } from "node:test";
import { parseResponse, ruFetch } from "./ruproxy.js";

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
