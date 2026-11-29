import assert from "node:assert/strict";
import { test } from "node:test";
import { confirmDeviceCode, forms } from "./kinopubweb.js";
import { d1 } from "./d1.testing.js";
import { ensureSchema, writeState } from "./kinopoisk.js";

const LOGIN = `<html><head><meta name="csrf-param" content="_csrf"><meta name="csrf-token" content="T0K"></head>
<body><form id="login-form" action="/user/login" method="post">
<input type="hidden" name="_csrf" value="T0K">
<input type="text" name="LoginForm[username]" value="">
<input type="password" name="LoginForm[password]">
<input type="checkbox" name="LoginForm[rememberMe]" value="1">
<button type="submit">Войти</button></form></body></html>`;
const DEVICE = `<form action="/device" method="post"><input type="hidden" name="_csrf" value="T2">
<input type="text" name="DeviceForm[code]"><button>Активировать</button></form>`;

test("forms: fields, hidden values, absolute action", () => {
  const [form] = forms(LOGIN, "https://kino.pub/user/login");
  assert.equal(form.action, "https://kino.pub/user/login");
  assert.equal(form.method, "post");
  assert.deepEqual(form.inputs.map((i) => `${i.name}:${i.type}`),
    ["_csrf:hidden", "LoginForm[username]:text", "LoginForm[password]:password", "LoginForm[rememberMe]:checkbox"]);
});

function site({ refuseLogin = false } = {}) {
  const posts = [];
  const impl = async (url, init) => {
    const u = new URL(url);
    const cookie = init.headers.Cookie || "";
    const body = init.body ? Object.fromEntries(new URLSearchParams(init.body)) : null;
    if (body) posts.push({ path: u.pathname, body, cookie });
    const page = (html, status = 200, extra = {}) => {
      const headers = new Headers({ "Content-Type": "text/html", ...extra });
      return new Response(html, { status, headers });
    };
    if (u.pathname === "/user/login" && init.method === "GET") return page(LOGIN, 200, { "Set-Cookie": "_csrf=c1; path=/" });
    if (u.pathname === "/user/login") {
      if (refuseLogin) return page(LOGIN);
      assert.match(cookie, /_csrf=c1/);
      return page("", 302, { Location: "/", "Set-Cookie": "_identity=id1; path=/" });
    }
    if (u.pathname === "/") return page("<h1>Главная</h1>");
    if (u.pathname === "/device" && init.method === "GET") {
      assert.match(cookie, /_identity=id1/);
      return page(DEVICE);
    }
    if (u.pathname === "/device") return page("<p>Устройство активировано</p>");
    throw new Error(`unexpected ${url}`);
  };
  return { impl, posts };
}

test("signs in and types the device code, keeping cookies across the redirect", async () => {
  const { impl, posts } = site();
  const env = { KINOPUB_LOGIN: "me@example.com", KINOPUB_PASSWORD: "secret" };
  const result = await confirmDeviceCode(env, "ABC123", impl);
  assert.equal(result.ok, true, JSON.stringify(result));
  assert.deepEqual(posts[0].body, { _csrf: "T0K", "LoginForm[username]": "me@example.com",
    "LoginForm[password]": "secret", "LoginForm[rememberMe]": "1" });
  assert.deepEqual(posts[1].body, { _csrf: "T2", "DeviceForm[code]": "ABC123" });
  assert.equal(JSON.stringify(result).includes("secret"), false, "the report never holds the password");
});

test("a refused sign-in stops before the device page", async () => {
  const { impl, posts } = site({ refuseLogin: true });
  const result = await confirmDeviceCode({ KINOPUB_LOGIN: "me", KINOPUB_PASSWORD: "bad" }, "ABC123", impl);
  assert.equal(result.ok, false);
  assert.equal(result.error, "sign-in refused");
  assert.equal(posts.length, 1);
});

test("a code from e-mail after the password: read from D1, typed, then the device code", async () => {
  const db = d1();
  await ensureSchema(db);
  await writeState(db, "kinopub:mailcode", JSON.stringify({ code: "482913", at: new Date().toISOString() }), 900);
  const posts = [];
  const CODE = `<form action="/user/confirm" method="post"><input type="hidden" name="_csrf" value="T3">
<input type="text" name="ConfirmForm[code]"><button>OK</button></form>`;
  const impl = async (url, init) => {
    const u = new URL(url);
    const body = init.body ? Object.fromEntries(new URLSearchParams(init.body)) : null;
    if (body) posts.push({ path: u.pathname, body });
    const page = (html, status = 200, extra = {}) => new Response(html, { status, headers: new Headers({ "Content-Type": "text/html", ...extra }) });
    if (u.pathname === "/user/login" && init.method === "GET") return page(LOGIN);
    if (u.pathname === "/user/login") return page("", 302, { Location: "/user/confirm" });
    if (u.pathname === "/user/confirm" && init.method === "GET") return page(CODE);
    if (u.pathname === "/user/confirm") return page("", 302, { Location: "/" });
    if (u.pathname === "/") return page("<h1>Главная</h1>");
    if (u.pathname === "/device" && init.method === "GET") return page(DEVICE);
    if (u.pathname === "/device") return page("<p>Готово</p>");
    throw new Error(`unexpected ${url}`);
  };
  const result = await confirmDeviceCode({ CATALOG: db, KINOPUB_LOGIN: "me", KINOPUB_PASSWORD: "pw" }, "ABC123", impl,
    { mail: { pause: async () => {} } });
  assert.equal(result.ok, true, JSON.stringify(result));
  assert.deepEqual(posts.map((p) => p.path), ["/user/login", "/user/confirm", "/device"]);
  assert.equal(posts[1].body["ConfirmForm[code]"], "482913");
});
