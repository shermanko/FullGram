import assert from "node:assert/strict";
import { createHash, createHmac, webcrypto } from "node:crypto";
import { readFile } from "node:fs/promises";
import test from "node:test";

globalThis.crypto ??= webcrypto;
const workerSource = await readFile(new URL("../src/index.js", import.meta.url));
const { default: worker } = await import(`data:text/javascript;base64,${workerSource.toString("base64")}`);

function makeFixture() {
  const data = new Map();
  const env = {
    SESSION_SECRET: "test-signing-key-only",
    TG_BOT_TOKEN: "mock-telegram-bot-token",
    BOT_USERNAME: "TestFullGramBot",
    ADMIN_TG_ID: "60001",
    FULLGRAM_KV: {
      get: async key => data.get(key),
      put: async (key, value) => { data.set(key, value); }
    }
  };
  const request = (path, init) => worker.fetch(new Request(`https://fullgram.test${path}`, init), env, {});
  const post = (path, body, headers) => request(path, { method: "POST", body: JSON.stringify(body), headers });
  return { env, data, request, post };
}

test("cloud sessions require Telegram proof on new devices and keep enrollment codes scoped", async t => {
  const { env, data, request, post } = makeFixture();
  const peerId = "60002";
  const deviceSecret = "test-device-secret-0000001";
  const deviceHash = createHash("sha256").update(deviceSecret).digest("hex");
  data.set(`fg_device_session:${peerId}`, JSON.stringify({ hashes: [deviceHash] }));
  assert.equal((await post("/auth/session", { peerId, deviceSecret })).status, 403);

  let botMessage;
  t.mock.method(globalThis, "fetch", async (_url, init) => {
    botMessage = JSON.parse(init.body);
    return new Response('{"ok":true}');
  });
  const webhookSecret = createHash("sha256").update(`${env.SESSION_SECRET}:tg-webhook`).digest("hex").slice(0, 48);
  const update = { message: { from: { id: Number(peerId) }, chat: { id: Number(peerId), type: "private" }, text: "/device" } };
  assert.equal((await post("/telegram-webhook", update)).status, 403);
  assert.equal(botMessage, undefined);
  assert.equal((await post("/telegram-webhook", update, { "X-Telegram-Bot-Api-Secret-Token": webhookSecret })).status, 200);
  assert.equal(botMessage.chat_id, Number(peerId));
  const proof = botMessage.text.match(/<code>(fg1\.[\w.-]+)<\/code>/)[1];
  const me = async token => (await request("/auth/me", { headers: { Authorization: `Bearer ${token}` } })).json();
  assert.equal((await me(proof)).authenticated, false);
  assert.equal((await post("/auth/session", { peerId: "60003", deviceSecret, proof })).status, 403);

  const enrollment = await post("/auth/session", { peerId, deviceSecret, proof });
  assert.equal(enrollment.status, 200);
  const { token } = await enrollment.json();
  assert.equal((await me(token)).userId, peerId);
  assert.equal((await me(token)).isAdmin, false);
  assert.equal((await post("/auth/session", { peerId, deviceSecret })).status, 200);
  assert.equal((await post("/auth/session", { peerId, deviceSecret: `${deviceSecret}other` })).status, 403);
});

test("legacy user sessions are rejected and existing authorized administrator sessions still work", async () => {
  const { env, request } = makeFixture();
  const me = async (uid, role) => {
    const payload = Buffer.from(JSON.stringify({ uid, role, exp: Math.floor(Date.now() / 1000) + 60 })).toString("base64url");
    const signature = createHmac("sha256", env.SESSION_SECRET).update(`fg1.${payload}`).digest("base64url");
    return (await request("/auth/me", { headers: { Authorization: `Bearer fg1.${payload}.${signature}` } })).json();
  };
  assert.equal((await me("60002", "user")).authenticated, false);
  assert.equal((await me("60002", "admin")).authenticated, false);
  assert.equal((await me(env.ADMIN_TG_ID, "admin")).isAdmin, true);
});

test("session enrollment limits request bodies even without Content-Length", async () => {
  const { request } = makeFixture();
  const body = new ReadableStream({
    start(controller) {
      controller.enqueue(new Uint8Array(8193));
      controller.close();
    }
  });
  const response = await request("/auth/session", { method: "POST", body, duplex: "half" });
  assert.equal(response.status, 400);
  assert.equal((await response.json()).error, "Request body too large");
});
