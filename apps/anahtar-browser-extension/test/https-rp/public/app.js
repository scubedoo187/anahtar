const result = document.querySelector("#result");
const requestButton = document.querySelector("#get-assertion");
const unsupportedButton = document.querySelector("#unsupported");
const cancelButton = document.querySelector("#cancel-assertion");
let activeAbortController;

function decodeBase64Url(value) {
  const padded = value.replaceAll("-", "+").replaceAll("_", "/").padEnd(Math.ceil(value.length / 4) * 4, "=");
  return Uint8Array.from(atob(padded), (character) => character.charCodeAt(0));
}

function encodeBase64Url(value) {
  const bytes = new Uint8Array(value);
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replaceAll("+", "-").replaceAll("/", "_").replaceAll("=", "");
}

function credentialToJSON(credential) {
  if (typeof credential.toJSON === "function") {
    return credential.toJSON();
  }
  return {
    id: credential.id,
    rawId: encodeBase64Url(credential.rawId),
    type: credential.type,
    response: {
      authenticatorData: encodeBase64Url(credential.response.authenticatorData),
      clientDataJSON: encodeBase64Url(credential.response.clientDataJSON),
      signature: encodeBase64Url(credential.response.signature),
      ...(credential.response.userHandle ? { userHandle: encodeBase64Url(credential.response.userHandle) } : {}),
    },
    clientExtensionResults: credential.getClientExtensionResults(),
  };
}

async function requestAssertion(userVerification = "discouraged", signal) {
  result.className = "";
  result.textContent = "Waiting for Chrome and Anahtar…";
  const options = await fetch("/challenge", { method: "POST" }).then((response) => response.json());
  const credential = await navigator.credentials.get({
    publicKey: {
      challenge: decodeBase64Url(options.challenge),
      rpId: options.rpId,
      allowCredentials: [{ type: "public-key", id: decodeBase64Url(options.credentialId) }],
      userVerification,
      timeout: 300_000,
    },
    signal,
  });
  const credentialJSON = credentialToJSON(credential);
  const verification = await fetch("/verify", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ challenge: options.challenge, credential: credentialJSON }),
  }).then(async (response) => ({ ok: response.ok, body: await response.json() }));
  if (!verification.ok || !verification.body.verified) {
    throw new Error(verification.body.error ?? "RP verification failed");
  }
  result.className = "success";
  result.textContent = `Verified browser PublicKeyCredential\nES256 signature valid\nCounter: ${verification.body.signatureCounter}`;
  globalThis.__anahtarFixtureResult = {
    verified: true,
    constructor: credential.constructor.name,
    responseConstructor: credential.response.constructor.name,
    signatureCounter: verification.body.signatureCounter,
  };
}

async function run(userVerification) {
  requestButton.disabled = true;
  unsupportedButton.disabled = true;
  activeAbortController = new AbortController();
  cancelButton.disabled = false;
  try {
    await requestAssertion(userVerification, activeAbortController.signal);
  } catch (error) {
    result.className = "error";
    result.textContent = `${error.name}: ${error.message}`;
    globalThis.__anahtarFixtureResult = { verified: false, name: error.name, message: error.message };
  } finally {
    activeAbortController = undefined;
    cancelButton.disabled = true;
    requestButton.disabled = false;
    unsupportedButton.disabled = false;
  }
}

requestButton.addEventListener("click", () => { void run("discouraged"); });
cancelButton.addEventListener("click", () => { activeAbortController?.abort(); });
unsupportedButton.addEventListener("click", () => { void run("required"); });
