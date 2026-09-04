const i18n = globalThis.chrome?.i18n ?? globalThis.browser?.i18n;
const localized = (key, fallback) => i18n?.getMessage(key) || fallback;
for (const element of document.querySelectorAll("[data-i18n]")) {
  element.textContent = localized(element.dataset.i18n, element.textContent);
}
document.documentElement.lang = i18n?.getUILanguage?.() || "en";

const ASSERT_TYPE = "anahtar.passkey.assert";

const runtimeApi = globalThis.browser?.runtime ?? globalThis.chrome?.runtime;
const form = document.querySelector("#assert-form");
const rpIdInput = document.querySelector("#rp-id");
const originInput = document.querySelector("#origin");
const challengeInput = document.querySelector("#challenge");
const credentialIdInput = document.querySelector("#credential-id");
const includeClientDataInput = document.querySelector("#include-client-data");
const clientDataJsonInput = document.querySelector("#client-data-json");
const responseOutput = document.querySelector("#response");
const showRawResponseInput = document.querySelector("#show-raw-response");
const proxyStatusOutput = document.querySelector("#proxy-status");
const enableProxyButton = document.querySelector("#enable-proxy");
const disableProxyButton = document.querySelector("#disable-proxy");
let lastDisplayValue = null;
let lastRpId = null;

function requestId() {
  if (globalThis.crypto?.randomUUID) {
    return globalThis.crypto.randomUUID();
  }
  return `dev-${Date.now()}-${Math.random().toString(36).slice(2)}`;
}

function generatedClientDataJSON() {
  return JSON.stringify({
    type: "webauthn.get",
    challenge: challengeInput.value.trim(),
    origin: originInput.value.trim(),
  });
}

function refreshClientDataPreview() {
  if (includeClientDataInput.checked) {
    clientDataJsonInput.value = generatedClientDataJSON();
    clientDataJsonInput.disabled = true;
  } else {
    clientDataJsonInput.disabled = false;
  }
}

function buildRequest() {
  const credentialId = credentialIdInput.value.trim();
  const clientDataJSON = includeClientDataInput.checked
    ? generatedClientDataJSON()
    : clientDataJsonInput.value.trim();

  return {
    id: requestId(),
    type: ASSERT_TYPE,
    params: {
      rpId: rpIdInput.value.trim(),
      origin: originInput.value.trim(),
      challenge: challengeInput.value.trim(),
      credentialId: credentialId === "" ? undefined : credentialId,
      clientDataJSON: clientDataJSON === "" ? undefined : clientDataJSON,
    },
  };
}

function sendBackgroundMessage(message) {
  if (globalThis.browser?.runtime?.sendMessage) {
    return globalThis.browser.runtime.sendMessage(message);
  }
  return new Promise((resolve, reject) => {
    globalThis.chrome.runtime.sendMessage(message, (response) => {
      const error = globalThis.chrome.runtime.lastError;
      if (error) {
        reject(new Error(error.message));
        return;
      }
      resolve(response);
    });
  });
}

function redactedCredential(credentialId) {
  if (typeof credentialId !== "string" || credentialId.length === 0) {
    return "unavailable";
  }
  return credentialId.length <= 6 ? "••••" : `••••${credentialId.slice(-6)}`;
}

function safeDisplay(value) {
  if (value?.status === "sending") {
    return { status: "awaiting native approval", rpId: lastRpId ?? "unavailable" };
  }
  if (value?.ok === true && value.response?.ok === true) {
    return {
      status: "approved",
      rpId: lastRpId ?? "unavailable",
      credential: redactedCredential(value.response.data?.credentialId),
      signatureCounter: value.response.data?.signatureCounter ?? "unavailable",
    };
  }
  if (value?.ok === true && value.response?.ok === false) {
    return { status: "not completed", rpId: lastRpId ?? "unavailable", errorKind: value.response.error?.kind ?? "unknown" };
  }
  return { status: "request failed", rpId: lastRpId ?? "unavailable" };
}

function renderDisplay() {
  if (showRawResponseInput.checked) {
    responseOutput.textContent = typeof lastDisplayValue === "string"
      ? lastDisplayValue
      : JSON.stringify(lastDisplayValue, null, 2);
    return;
  }
  responseOutput.textContent = JSON.stringify(safeDisplay(lastDisplayValue), null, 2);
}

function display(value) {
  lastDisplayValue = value;
  renderDisplay();
}

function renderProxyStatus(status) {
  if (!status?.supported) {
    proxyStatusOutput.textContent = localized("previewUnavailable", "The browser sign-in preview isn't available in this browser.");
    enableProxyButton.disabled = true;
    disableProxyButton.disabled = true;
    return;
  }
  proxyStatusOutput.textContent = status.enabled
    ? localized("previewEnabled", "The preview is on. Anahtar will ask before every sign-in.")
    : localized("previewDisabled", "The preview is off. Your browser will use its usual sign-in method.");
  enableProxyButton.disabled = status.enabled;
  disableProxyButton.disabled = !status.enabled;
}

async function refreshProxyStatus() {
  try {
    const result = await sendBackgroundMessage({ type: "anahtar.alpha.webAuthnProxy.status" });
    if (result?.ok) {
      renderProxyStatus(result.status);
    } else {
      proxyStatusOutput.textContent = localized("statusUnavailable", "Anahtar couldn't check the browser connection.");
    }
  } catch {
    proxyStatusOutput.textContent = localized("statusUnavailable", "Anahtar couldn't check the browser connection.");
  }
}

async function setProxyEnabled(enable) {
  try {
    const result = await sendBackgroundMessage({
      type: enable ? "anahtar.alpha.webAuthnProxy.enable" : "anahtar.alpha.webAuthnProxy.disable",
    });
    if (!result?.ok) {
      throw new Error("proxy request failed");
    }
    renderProxyStatus(result.status);
  } catch {
    proxyStatusOutput.textContent = enable
      ? localized("enableFailed", "Anahtar couldn't turn on the preview.")
      : localized("disableFailed", "Anahtar couldn't turn off the preview.");
  }
}

showRawResponseInput.addEventListener("change", renderDisplay);
enableProxyButton.addEventListener("click", () => { void setProxyEnabled(true); });
disableProxyButton.addEventListener("click", () => { void setProxyEnabled(false); });

for (const input of [rpIdInput, originInput, challengeInput, includeClientDataInput]) {
  input.addEventListener("input", refreshClientDataPreview);
  input.addEventListener("change", refreshClientDataPreview);
}

form.addEventListener("submit", async (event) => {
  event.preventDefault();
  const request = buildRequest();
  lastRpId = request.params.rpId || null;
  display({ status: "sending" });
  try {
    const response = await sendBackgroundMessage({
      type: "anahtar.devSmoke.sendAssert",
      request,
    });
    display(response);
  } catch (error) {
    display({ ok: false, error: { message: error.message } });
  }
});

refreshClientDataPreview();
void refreshProxyStatus();
