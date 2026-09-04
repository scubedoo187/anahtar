importScripts("webauthn-proxy.js");

const NATIVE_HOST = "com.anahtar.passkey";
const ASSERT_TYPE = "anahtar.passkey.assert";

const runtimeApi = globalThis.browser?.runtime ?? globalThis.chrome?.runtime;

function sendNativeMessage(message) {
  if (!runtimeApi?.sendNativeMessage) {
    return Promise.reject(new Error("native messaging API is unavailable"));
  }

  if (globalThis.browser?.runtime?.sendNativeMessage) {
    return globalThis.browser.runtime.sendNativeMessage(NATIVE_HOST, message);
  }

  return new Promise((resolve, reject) => {
    globalThis.chrome.runtime.sendNativeMessage(NATIVE_HOST, message, (response) => {
      const error = globalThis.chrome.runtime.lastError;
      if (error) {
        reject(new Error(error.message));
        return;
      }
      resolve(response);
    });
  });
}

const PROXY_SESSION_KEY = "anahtarWebAuthnProxyEnabled";

const proxySessionState = {
  getEnabled() {
    return new Promise((resolve, reject) => {
      globalThis.chrome?.storage?.session?.get(PROXY_SESSION_KEY, (values) => {
        const error = globalThis.chrome?.runtime?.lastError;
        if (error) {
          reject(new Error(error.message));
          return;
        }
        resolve(values?.[PROXY_SESSION_KEY] === true);
      });
    });
  },
  setEnabled(enabled) {
    return new Promise((resolve, reject) => {
      globalThis.chrome?.storage?.session?.set({ [PROXY_SESSION_KEY]: enabled }, () => {
        const error = globalThis.chrome?.runtime?.lastError;
        if (error) {
          reject(new Error(error.message));
          return;
        }
        resolve();
      });
    });
  },
};

const webAuthnProxyController = globalThis.AnahtarWebAuthnProxy?.createController({
  proxyApi: globalThis.chrome?.webAuthenticationProxy,
  sendNativeMessage,
  stateStore: proxySessionState,
});
void webAuthnProxyController?.initialize().catch(() => {});

function validateSmokeRequest(request) {
  if (!request || request.type !== ASSERT_TYPE) {
    throw new Error("unsupported request type");
  }
  const params = request.params ?? {};
  for (const field of ["rpId", "origin", "challenge"]) {
    if (typeof params[field] !== "string" || params[field].trim() === "") {
      throw new Error(`${field} is required`);
    }
  }
  if (params.credentialId != null && typeof params.credentialId !== "string") {
    throw new Error("credentialId must be a string when provided");
  }
  if (params.clientDataJSON != null && typeof params.clientDataJSON !== "string") {
    throw new Error("clientDataJSON must be a string when provided");
  }
}

runtimeApi.onMessage.addListener((message, _sender, sendResponse) => {
  if (message?.type === "anahtar.devSmoke.sendAssert") {
    (async () => {
      const request = message.request;
      validateSmokeRequest(request);
      const response = await sendNativeMessage(request);
      sendResponse({ ok: true, response });
    })().catch((error) => {
      sendResponse({ ok: false, error: { message: error.message } });
    });
    return true;
  }

  if (message?.type === "anahtar.alpha.webAuthnProxy.status") {
    (async () => {
      if (!webAuthnProxyController) {
        sendResponse({ ok: true, status: { supported: false, enabled: false, initialized: true, pendingRequests: 0 } });
        return;
      }
      await webAuthnProxyController.initialize();
      sendResponse({ ok: true, status: webAuthnProxyController.status() });
    })().catch((error) => {
      sendResponse({ ok: false, error: { message: error.message } });
    });
    return true;
  }

  if (message?.type === "anahtar.alpha.webAuthnProxy.enable" || message?.type === "anahtar.alpha.webAuthnProxy.disable") {
    (async () => {
      if (!webAuthnProxyController) {
        throw new Error("Chrome WebAuthenticationProxy is unavailable");
      }
      const status = message.type.endsWith(".enable")
        ? await webAuthnProxyController.enable()
        : await webAuthnProxyController.disable();
      sendResponse({ ok: true, status });
    })().catch((error) => {
      sendResponse({ ok: false, error: { message: error.message } });
    });
    return true;
  }

  return false;
});
