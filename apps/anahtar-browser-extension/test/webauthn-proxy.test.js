const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");

const proxy = require("../src/webauthn-proxy.js");
const fixture = JSON.parse(fs.readFileSync(path.join(__dirname, "fixtures", "chrome-web-authentication-proxy-get.json"), "utf8"));

function withDetails(mutator) {
  const copy = structuredClone(fixture);
  const details = JSON.parse(copy.requestDetailsJson);
  mutator(details);
  copy.requestDetailsJson = JSON.stringify(details);
  return copy;
}

test("converts Chrome proxy fixture into a strict native assertion request", () => {
  const result = proxy.buildNativeAssertionRequest(fixture, () => "proxy-request-1");
  assert.equal(result.browserRequestId, -339495685);
  assert.deepEqual(result.nativeRequest, {
    id: "proxy-request-1",
    type: "anahtar.passkey.assert",
    params: {
      rpId: "passkey.test",
      origin: "https://passkey.test:8443",
      challenge: "AQIDBA",
      credentialId: "BQYH",
      clientDataJSON: JSON.stringify({
        type: "webauthn.get",
        challenge: "AQIDBA",
        origin: "https://passkey.test:8443",
        crossOrigin: false,
      }),
    },
  });
});

test("rejects unsafe or unsupported Chrome request options before native messaging", () => {
  const cases = [
    [withDetails((details) => { details.userVerification = "required"; }), "user_verification_required"],
    [withDetails((details) => { details.allowCredentials.push({ id: "CAkK", type: "public-key" }); }), "unsupported_allow_credentials"],
    [withDetails((details) => { details.allowCredentials = { length: 0 }; }), "unsupported_allow_credentials"],
    [withDetails((details) => { details.extensions.largeBlob = { read: true }; }), "unsupported_extensions"],
    [withDetails((details) => { details.extensions.remoteDesktopClientOverride.sameOriginWithAncestors = false; }), "origin_unavailable"],
    [withDetails((details) => { details.rpId = "other.test"; }), "invalid_request"],
  ];
  for (const [details, code] of cases) {
    assert.throws(() => proxy.buildNativeAssertionRequest(details, () => "unused"), (error) => error.code === code);
  }
});

test("maps a native assertion into WebAuthn JSON without exposing a partial credential", () => {
  const response = proxy.completeGetResponseFromNative({
    ok: true,
    data: {
      credentialId: "Y3JlZA",
      authenticatorData: "o3mm9u6vuaVeN4wRgDTidR5oL6ufLTCrE9ISVYbOGUcBAAAAAQ",
      clientDataJSON: "{\"type\":\"webauthn.get\",\"challenge\":\"AQIDBA\",\"origin\":\"https://passkey.test:8443\",\"crossOrigin\":false}",
      signature: "MEQCIA",
      userHandle: "c21va2UtdXNlcg",
      signatureCounter: 1,
    },
  });
  assert.equal(response.id, "Y3JlZA");
  assert.equal(response.rawId, "Y3JlZA");
  assert.equal(response.type, "public-key");
  assert.equal(response.response.clientDataJSON, Buffer.from("{\"type\":\"webauthn.get\",\"challenge\":\"AQIDBA\",\"origin\":\"https://passkey.test:8443\",\"crossOrigin\":false}", "utf8").toString("base64url"));
  assert.equal(response.response.userHandle, "c21va2UtdXNlcg");
  assert.throws(() => proxy.completeGetResponseFromNative({ ok: true, data: { credentialId: "bad+id" } }), (error) => error.code === "invalid_request");
  assert.throws(() => proxy.completeGetResponseFromNative({
    ok: true,
    data: {
      credentialId: "Y3JlZA",
      authenticatorData: "YXV0aA",
      clientDataJSON: "가".repeat(64 * 1024),
      signature: "c2ln",
    },
  }), (error) => error.code === "malformed_response");
});

function makeEvent() {
  const listeners = new Set();
  return {
    addListener(listener) { listeners.add(listener); },
    removeListener(listener) { listeners.delete(listener); },
    async emit(details) { await Promise.all([...listeners].map((listener) => listener(details))); },
  };
}

function validNativeResponse() {
  return {
    ok: true,
    data: {
      credentialId: "Y3JlZA",
      authenticatorData: "YXV0aA",
      clientDataJSON: "{\"type\":\"webauthn.get\",\"challenge\":\"AQIDBA\",\"origin\":\"https://passkey.test:8443\",\"crossOrigin\":false}",
      signature: "c2ln",
      userHandle: null,
    },
  };
}

test("controller attaches explicitly and completes a valid browser request", async () => {
  const onGetRequest = makeEvent();
  const onRequestCanceled = makeEvent();
  const completions = [];
  const messages = [];
  const proxyApi = {
    onGetRequest,
    onRequestCanceled,
    attachCalls: 0,
    detachCalls: 0,
    async attach() { this.attachCalls += 1; },
    async detach() { this.detachCalls += 1; },
    async completeGetRequest(details) { completions.push(details); },
  };
  const controller = proxy.createController({
    proxyApi,
    sendNativeMessage: async (message) => { messages.push(message); return validNativeResponse(); },
    makeRequestId: () => "native-request-1",
  });
  assert.deepEqual(await controller.enable(), { supported: true, enabled: true, initialized: true, pendingRequests: 0 });
  await onGetRequest.emit(fixture);
  assert.equal(proxyApi.attachCalls, 1);
  assert.equal(messages.length, 1);
  assert.equal(messages[0].type, "anahtar.passkey.assert");
  assert.equal(completions.length, 1);
  assert.equal(completions[0].requestId, fixture.requestId);
  assert.ok(typeof completions[0].responseJson === "string");
  assert.deepEqual(await controller.disable(), { supported: true, enabled: false, initialized: true, pendingRequests: 0 });
  assert.equal(proxyApi.detachCalls, 2);
});

test("controller restores explicit enable state across a worker restart", async () => {
  const session = { enabled: false };
  const stateStore = {
    async getEnabled() { return session.enabled; },
    async setEnabled(value) { session.enabled = value; },
  };
  const firstApi = {
    onGetRequest: makeEvent(),
    onRequestCanceled: makeEvent(),
    async attach() {},
    async detach() {},
    async completeGetRequest() {},
  };
  const first = proxy.createController({ proxyApi: firstApi, stateStore, sendNativeMessage: async () => validNativeResponse() });
  await first.enable();
  assert.equal(session.enabled, true);

  const completions = [];
  const messages = [];
  const restartedApi = {
    onGetRequest: makeEvent(),
    onRequestCanceled: makeEvent(),
    async attach() { throw new Error("restart must not silently re-attach"); },
    async detach() { throw new Error("enabled restart must not detach"); },
    async completeGetRequest(details) { completions.push(details); },
  };
  const restarted = proxy.createController({
    proxyApi: restartedApi,
    stateStore,
    sendNativeMessage: async (message) => { messages.push(message); return validNativeResponse(); },
    makeRequestId: () => "restart-native-request",
  });
  await restarted.initialize();
  assert.equal(restarted.status().enabled, true);
  await restartedApi.onGetRequest.emit(fixture);
  assert.equal(messages.length, 1);
  assert.equal(completions.length, 1);
});

test("controller sends native cancellation and discards a late assertion response", async () => {
  const onGetRequest = makeEvent();
  const onRequestCanceled = makeEvent();
  const completions = [];
  const messages = [];
  let resolveAssertion;
  const proxyApi = {
    onGetRequest,
    onRequestCanceled,
    async attach() {},
    async detach() {},
    async completeGetRequest(details) { completions.push(details); },
  };
  const ids = ["native-request-2", "cancel-request-2"];
  const controller = proxy.createController({
    proxyApi,
    sendNativeMessage: (message) => {
      messages.push(message);
      if (message.type === "anahtar.passkey.cancel") {
        return Promise.resolve({ ok: true });
      }
      return new Promise((resolve) => { resolveAssertion = resolve; });
    },
    makeRequestId: () => ids.shift(),
  });
  await controller.enable();
  const pendingGet = onGetRequest.emit(fixture);
  await Promise.resolve();
  await onRequestCanceled.emit(fixture.requestId);
  resolveAssertion(validNativeResponse());
  await pendingGet;
  assert.deepEqual(messages.map((message) => message.type), ["anahtar.passkey.assert", "anahtar.passkey.cancel"]);
  assert.equal(messages[1].requestId, "native-request-2");
  assert.equal(completions.length, 0);
});

test("normalizes native errors without returning internal error text", () => {
  assert.deepEqual(proxy.browserErrorFromNative({ error: { kind: "approval_timeout", message: "secret-like implementation detail" } }), {
    name: "NotAllowedError",
    message: "The Anahtar passkey request timed out.",
  });
  assert.deepEqual(proxy.browserErrorFromNative({ error: { kind: "unknown", message: "do not leak" } }), {
    name: "NotAllowedError",
    message: "Anahtar could not complete the passkey request.",
  });
});
