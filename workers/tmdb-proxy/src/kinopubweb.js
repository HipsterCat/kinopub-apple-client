/**
 * The worker confirms its own device code on the kino.pub site, with Sasha's account
 * (secrets KINOPUB_LOGIN, KINOPUB_PASSWORD; Sasha 2026-11-29). So activation needs no code
 * typed by hand, and a session kino.pub retires is replaced on the next run by itself.
 *
 * As a browser does it: GET the login page (cookies + hidden fields such as a CSRF token),
 * POST the form with the login and password, then GET the device page and POST the user
 * code. Forms are read from the HTML, not hard-coded: the form holding a password input is
 * the login form, the one whose text input sits next to "code"/"device" is the device form.
 * Every step is reported (status, where it landed), never the password or cookies.
 *
 * Unverified against the live site from here (the cloud container cannot reach kino.pub):
 * a captcha or a changed page shows up as a failed step in the report, and the manual code
 * still works. Site base: KINOPUB_SITE (default https://kino.pub).
 */

import { waitForMailCode } from "./kinopubmail.js";

const SITE = "https://kino.pub";
const BROWSER_UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.1 Safari/605.1.15";
const TIMEOUT_MS = 15000;

function site(env) { return (env.KINOPUB_SITE || SITE).replace(/\/$/, ""); }

/** A tiny cookie jar over fetch, following redirects by hand so cookies on 302s are kept. */
export function browser(fetchImpl = fetch) {
  const jar = new Map();
  async function go(url, { method = "GET", form = null, referer = null } = {}) {
    let target = url;
    let init = { method, form };
    if (method === "GET" && form) {
      const u = new URL(url);
      for (const [k, v] of Object.entries(form)) u.searchParams.set(k, v);
      target = u.toString();
      init = { method, form: null };
    }
    for (let hop = 0; hop < 6; hop++) {
      const headers = {
        "User-Agent": BROWSER_UA,
        Accept: "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
        "Accept-Language": "ru-RU,ru;q=0.9,en;q=0.8",
      };
      if (jar.size) headers.Cookie = [...jar].map(([k, v]) => `${k}=${v}`).join("; ");
      if (referer) headers.Referer = referer;
      let body;
      if (init.form) {
        headers["Content-Type"] = "application/x-www-form-urlencoded";
        headers.Origin = new URL(target).origin;
        body = new URLSearchParams(init.form).toString();
      }
      const response = await fetchImpl(target, {
        method: init.method, headers, body, redirect: "manual", signal: AbortSignal.timeout(TIMEOUT_MS),
      });
      for (const line of response.headers.getSetCookie?.() || []) {
        const [pair] = line.split(";");
        const at = pair.indexOf("=");
        if (at > 0) jar.set(pair.slice(0, at).trim(), pair.slice(at + 1).trim());
      }
      const location = response.headers.get("Location");
      if (response.status >= 300 && response.status < 400 && location) {
        referer = target;
        target = new URL(location, target).toString();
        init = { method: "GET", form: null };
        continue;
      }
      return { status: response.status, url: target, html: await response.text() };
    }
    throw new Error("too many redirects");
  }
  return { go, jar };
}

const attr = (tag, name) => {
  const match = new RegExp(`\\b${name}\\s*=\\s*("([^"]*)"|'([^']*)'|([^\\s>]+))`, "i").exec(tag);
  return match ? decode(match[2] ?? match[3] ?? match[4] ?? "") : null;
};

function decode(value) {
  return value.replace(/&amp;/g, "&").replace(/&quot;/g, '"').replace(/&#39;/g, "'").replace(/&lt;/g, "<").replace(/&gt;/g, ">");
}

/** Forms in a page: `{ action, method, inputs: [{ name, type, value }] }`. */
export function forms(html, base) {
  const out = [];
  for (const match of html.matchAll(/<form\b([^>]*)>([\s\S]*?)<\/form>/gi)) {
    const inputs = [];
    for (const input of match[2].matchAll(/<(input|button)\b([^>]*)>/gi)) {
      const name = attr(input[2], "name");
      if (!name) continue;
      inputs.push({ name, type: (attr(input[2], "type") || (input[1].toLowerCase() === "button" ? "submit" : "text")).toLowerCase(),
                    value: attr(input[2], "value") ?? "" });
    }
    const action = attr(match[1], "action");
    out.push({ action: new URL(action || base, base).toString(), method: (attr(match[1], "method") || "get").toLowerCase(), inputs });
  }
  // A CSRF token in <meta> (Yii, Rails, Laravel) when the form has none.
  const meta = /<meta[^>]+name=["']csrf-param["'][^>]*content=["']([^"']+)["']/i.exec(html);
  const token = /<meta[^>]+name=["']csrf-token["'][^>]*content=["']([^"']+)["']/i.exec(html);
  if (meta && token) for (const form of out) if (!form.inputs.some((i) => i.name === meta[1])) form.inputs.push({ name: meta[1], type: "hidden", value: token[1] });
  return out;
}

function filled(form, fill) {
  const body = {};
  for (const input of form.inputs) {
    if (input.type === "checkbox" || input.type === "radio") continue;
    if (input.type === "submit") continue;
    body[input.name] = input.value;
  }
  // "Remember me" as a person would tick it.
  for (const input of form.inputs) if (input.type === "checkbox" && /remember/i.test(input.name)) body[input.name] = input.value || "1";
  return { ...body, ...fill(form) };
}

const CODE_FIELD = /code|otp|pin|token|verif|confirm|2fa|totp/i;
const textInputs = (form) => form.inputs.filter((i) => ["text", "email", "tel", ""].includes(i.type));

function step(name, page, extra = {}) {
  let path = page?.url;
  try { path = new URL(page.url).pathname; } catch { /* keep */ }
  return { step: name, status: page?.status ?? null, at: path ?? null, ...extra };
}

const captcha = (html) => /g-recaptcha|hcaptcha|cf-turnstile|smart-captcha|captcha/i.test(html);

/**
 * Signs in on the site and confirms `userCode`. `{ ok, steps }`. `ok` means the device page
 * accepted the code as far as the page shows; the token poll (src/kinopub.js) is the proof.
 */
export async function confirmDeviceCode(env, userCode, fetchImpl = fetch, options = {}) {
  const steps = [];
  const startedAt = new Date(Date.now() - 5000).toISOString();
  if (!env.KINOPUB_LOGIN || !env.KINOPUB_PASSWORD) return { ok: false, steps, error: "no KINOPUB_LOGIN / KINOPUB_PASSWORD" };
  const { go } = browser(fetchImpl);
  try {
    const loginPage = await go(`${site(env)}/user/login`);
    const loginForm = forms(loginPage.html, loginPage.url).find((form) => form.inputs.some((i) => i.type === "password"));
    steps.push(step("login page", loginPage, { form: Boolean(loginForm), captcha: captcha(loginPage.html) }));
    let signedIn = !loginForm && !/\/login/.test(new URL(loginPage.url).pathname);
    if (loginForm) {
      const password = loginForm.inputs.find((i) => i.type === "password");
      const user = textInputs(loginForm).find((i) => /user|login|email|name/i.test(i.name)) || textInputs(loginForm)[0];
      if (!user) return { ok: false, steps, error: "login form has no login field" };
      let after = await go(loginForm.action, {
        method: "POST", referer: loginPage.url,
        form: filled(loginForm, () => ({ [user.name]: env.KINOPUB_LOGIN, [password.name]: env.KINOPUB_PASSWORD })),
      });
      steps.push(step("login", after));
      // The site may then ask for a code sent to the account's e-mail (src/kinopubmail.js).
      const onDevice = /\/device/.test(new URL(after.url).pathname);
      const codeForm = onDevice ? null : forms(after.html, after.url).find((form) => !form.inputs.some((i) => i.type === "password")
        && textInputs(form).some((i) => CODE_FIELD.test(i.name)));
      if (codeForm) {
        const code = env.CATALOG ? await waitForMailCode(env.CATALOG, startedAt, options.mail) : null;
        steps.push({ step: "e-mail code", status: code ? "received" : "none" });
        if (!code) return { ok: false, steps, error: "no e-mail code (see KINOPUB_MAIL_FORWARD / Email Routing)" };
        const field = textInputs(codeForm).find((i) => CODE_FIELD.test(i.name));
        after = await go(codeForm.action, {
          method: codeForm.method === "get" ? "GET" : "POST", referer: after.url,
          form: filled(codeForm, () => ({ [field.name]: code })),
        });
      }
      const stillLogin = !/\/device/.test(new URL(after.url).pathname) && forms(after.html, after.url).some((form) => form.inputs.some((i) => i.type === "password")
        || textInputs(form).some((i) => CODE_FIELD.test(i.name) && !/device/i.test(i.name)));
      signedIn = after.status < 400 && !stillLogin;
      steps.push(step("signed in", after, { signed_in: signedIn, captcha: captcha(after.html) }));
    }
    if (!signedIn) return { ok: false, steps, error: "sign-in refused" };

    const devicePage = await go(`${site(env)}/device`);
    const deviceForm = forms(devicePage.html, devicePage.url)
      .find((form) => textInputs(form).some((i) => /code|device/i.test(i.name)))
      || forms(devicePage.html, devicePage.url).find((form) => form.method === "post" && textInputs(form).length === 1);
    steps.push(step("device page", devicePage, { form: Boolean(deviceForm) }));
    if (!deviceForm) return { ok: false, steps, error: "no device form" };
    const field = textInputs(deviceForm).find((i) => /code|device/i.test(i.name)) || textInputs(deviceForm)[0];
    const done = await go(deviceForm.action, {
      method: deviceForm.method === "get" ? "GET" : "POST", referer: devicePage.url,
      form: filled(deviceForm, () => ({ [field.name]: userCode })),
    });
    const refused = /неверн|не найден|invalid|expired|истек/i.test(done.html);
    steps.push(step("device code", done, { refused }));
    return { ok: done.status < 400 && !refused, steps };
  } catch (error) {
    return { ok: false, steps, error: error?.message || String(error) };
  }
}
