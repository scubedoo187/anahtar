/* Chrome WebAuthenticationProxy adapter.
 *
 * This module is deliberately side-effect free: P0 validates Chrome's serialized
 * event contract and response shape before P1 attaches the proxy in the service
 * worker. Do not replace navigator.credentials.get() in page or content-script
 * worlds; Chrome must construct the PublicKeyCredential itself.
 */
(function exposeWebAuthnProxyAdapter(root, factory) {
  const api = factory();
  if (typeof module !== "undefined" && module.exports) {
    module.exports = api;
  }
  root.AnahtarWebAuthnProxy = api;
})(globalThis, () => {
  const ASSERT_TYPE = "anahtar.passkey.assert";
  const MAX_FIELD_LENGTH = 64 * 1024;
  const BASE64URL = /^[A-Za-z0-9_-]+$/;

  class ProxyRequestError extends Error {
    constructor(code, message) {
      super(message);
      this.name = "ProxyRequestError";
      this.code = code;
    }
  }

  function requestId() {
    if (globalThis.crypto?.randomUUID) {
      return globalThis.crypto.randomUUID();
    }
    throw new ProxyRequestError("random_unavailable", "Secure request ID generation is unavailable.");
  }

  function requireBase64Url(value, field) {
    if (typeof value !== "string" || value.length === 0 || value.length > MAX_FIELD_LENGTH || !BASE64URL.test(value)) {
      throw new ProxyRequestError("invalid_request", `${field} must be base64url without padding.`);
    }
    return value;
  }

  function parseDetailsJson(details) {
    if (!details || !Number.isInteger(details.requestId) || typeof details.requestDetailsJson !== "string") {
      throw new ProxyRequestError("invalid_request", "Chrome WebAuthn proxy request is malformed.");
    }
    if (details.requestDetailsJson.length > MAX_FIELD_LENGTH) {
      throw new ProxyRequestError("oversized_request", "Chrome WebAuthn proxy request is too large.");
    }
    try {
      return JSON.parse(details.requestDetailsJson);
    } catch {
      throw new ProxyRequestError("invalid_request", "Chrome WebAuthn proxy request JSON is malformed.");
    }
  }

  function browserDerivedOrigin(requestDetails) {
    const override = requestDetails.extensions?.remoteDesktopClientOverride;
    if (!override || typeof override.origin !== "string" || override.sameOriginWithAncestors !== true) {
      throw new ProxyRequestError("origin_unavailable", "Chrome did not provide a same-origin caller origin.");
    }
    let url;
    try {
      url = new URL(override.origin);
    } catch {
      throw new ProxyRequestError("invalid_request", "Chrome provided an invalid caller origin.");
    }
    if (url.protocol !== "https:" || url.username || url.password || url.pathname !== "/" || url.search || url.hash) {
      throw new ProxyRequestError("invalid_request", "Chrome caller origin is unsupported.");
    }
    return url.origin;
  }

  function validateRelyingParty(origin, requestDetails) {
    if (typeof requestDetails.rpId !== "string" || requestDetails.rpId.length === 0 || requestDetails.rpId.length > 253) {
      throw new ProxyRequestError("invalid_request", "Chrome did not provide an RP ID.");
    }
    const rpId = requestDetails.rpId.toLowerCase().replace(/\.$/, "");
    const host = new URL(origin).hostname.toLowerCase().replace(/\.$/, "");
    if (host !== rpId) {
      throw new ProxyRequestError("invalid_request", "Chrome caller origin does not exactly match the RP ID.");
    }
    return rpId;
  }

  function singleCredentialId(requestDetails) {
    const credentials = requestDetails.allowCredentials;
    if (credentials == null) {
      return undefined;
    }
    if (!Array.isArray(credentials)) {
      throw new ProxyRequestError("unsupported_allow_credentials", "Chrome supplied an invalid allowed-credentials list.");
    }
    if (credentials.length === 0) {
      return undefined;
    }
    if (credentials.length !== 1) {
      throw new ProxyRequestError("unsupported_allow_credentials", "Anahtar currently supports at most one allowed credential.");
    }
    const credential = credentials[0];
    if (!credential || credential.type !== "public-key") {
      throw new ProxyRequestError("unsupported_allow_credentials", "Only public-key credentials are supported.");
    }
    return requireBase64Url(credential.id, "allowCredentials[0].id");
  }

  function rejectUnsupportedOptions(requestDetails) {
    if (requestDetails.userVerification === "required") {
      throw new ProxyRequestError("user_verification_required", "Anahtar does not yet support required user verification.");
    }
    if (requestDetails.userVerification != null && !["preferred", "discouraged"].includes(requestDetails.userVerification)) {
      throw new ProxyRequestError("invalid_request", "Chrome supplied an unknown user-verification policy.");
    }
    const extensions = requestDetails.extensions ?? {};
    const extensionKeys = Object.keys(extensions).filter((key) => key !== "remoteDesktopClientOverride");
    if (extensionKeys.length > 0) {
      throw new ProxyRequestError("unsupported_extensions", "WebAuthn extensions are not supported by Anahtar.");
    }
  }

  function buildClientDataJSON(challenge, origin) {
    return JSON.stringify({
      type: "webauthn.get",
      challenge,
      origin,
      crossOrigin: false,
    });
  }

  function buildNativeAssertionRequest(details, makeRequestId = requestId) {
    const requestDetails = parseDetailsJson(details);
    rejectUnsupportedOptions(requestDetails);
    const origin = browserDerivedOrigin(requestDetails);
    const rpId = validateRelyingParty(origin, requestDetails);
    const challenge = requireBase64Url(requestDetails.challenge, "challenge");
    const credentialId = singleCredentialId(requestDetails);
    const params = {
      rpId,
      origin,
      challenge,
      clientDataJSON: buildClientDataJSON(challenge, origin),
    };
    if (credentialId) {
      params.credentialId = credentialId;
    }
    return {
      browserRequestId: details.requestId,
      nativeRequest: {
        id: makeRequestId(),
        type: ASSERT_TYPE,
        params,
      },
    };
  }

  function base64UrlUtf8(value) {
    if (typeof value !== "string") {
      throw new ProxyRequestError("malformed_response", "clientDataJSON is missing or too large.");
    }
    const bytes = new TextEncoder().encode(value);
    if (bytes.length > MAX_FIELD_LENGTH) {
      throw new ProxyRequestError("malformed_response", "clientDataJSON is missing or too large.");
    }
    let binary = "";
    for (const byte of bytes) {
      binary += String.fromCharCode(byte);
    }
    return btoa(binary).replaceAll("+", "-").replaceAll("/", "_").replaceAll("=", "");
  }

  function completeGetResponseFromNative(nativeResponse) {
    const data = nativeResponse?.data;
    if (!nativeResponse?.ok || !data || typeof data !== "object") {
      throw new ProxyRequestError("malformed_response", "Anahtar did not return a successful assertion.");
    }
    const credentialId = requireBase64Url(data.credentialId, "credentialId");
    const authenticatorData = requireBase64Url(data.authenticatorData, "authenticatorData");
    const signature = requireBase64Url(data.signature, "signature");
    const response = {
      authenticatorData,
      clientDataJSON: base64UrlUtf8(data.clientDataJSON),
      signature,
    };
    if (data.userHandle != null) {
      response.userHandle = requireBase64Url(data.userHandle, "userHandle");
    }
    return {
      id: credentialId,
      rawId: credentialId,
      type: "public-key",
      response,
      clientExtensionResults: {},
    };
  }

  function browserErrorFromNative(nativeResponse) {
    const kind = nativeResponse?.error?.kind;
    const messageByKind = {
      cancelled: "The Anahtar passkey request was cancelled.",
      approval_timeout: "The Anahtar passkey request timed out.",
      locked: "Anahtar is locked.",
      app_unavailable: "Anahtar is unavailable.",
      request_in_progress: "Another Anahtar passkey request is in progress.",
      credential_not_found: "No matching Anahtar passkey is available.",
    };
    return {
      name: "NotAllowedError",
      message: messageByKind[kind] ?? "Anahtar could not complete the passkey request.",
    };
  }

  function createController({ proxyApi, sendNativeMessage, makeRequestId = requestId, stateStore }) {
    let enabled = false;
    let initialized = false;
    let initializePromise;
    let listenersRegistered = false;
    const pendingNativeRequestIDs = new Map();
    const sessionState = stateStore ?? {
      async getEnabled() { return false; },
      async setEnabled() {},
    };

    function supported() {
      return Boolean(
        proxyApi
          && typeof proxyApi.attach === "function"
          && typeof proxyApi.detach === "function"
          && typeof proxyApi.completeGetRequest === "function"
          && proxyApi.onGetRequest?.addListener
          && proxyApi.onRequestCanceled?.addListener
      );
    }

    async function completeError(browserRequestId, error) {
      const allowedDomExceptionNames = new Set(["NotAllowedError", "AbortError", "InvalidStateError", "NotSupportedError", "SecurityError"]);
      const browserError = error?.name && error?.message && allowedDomExceptionNames.has(error.name)
        ? { name: error.name, message: error.message }
        : browserErrorFromNative(error);
      await proxyApi.completeGetRequest({
        requestId: browserRequestId,
        error: browserError,
      });
    }

    async function cancelNativeRequest(nativeRequestId) {
      try {
        await sendNativeMessage({
          id: makeRequestId(),
          type: "anahtar.passkey.cancel",
          requestId: nativeRequestId,
        });
      } catch {
        // Browser cancellation still wins locally. The native host/app disconnect
        // paths bound any request that could not receive this best-effort cancel.
      }
    }

    async function handleGetRequest(details) {
      await initialize();
      if (!enabled) {
        await completeError(details?.requestId, { name: "NotAllowedError", message: "Anahtar passkey proxy is disabled." });
        return;
      }
      let request;
      try {
        request = buildNativeAssertionRequest(details, makeRequestId);
      } catch (error) {
        await completeError(details?.requestId, error);
        return;
      }
      pendingNativeRequestIDs.set(request.browserRequestId, request.nativeRequest.id);
      try {
        const nativeResponse = await sendNativeMessage(request.nativeRequest);
        if (pendingNativeRequestIDs.get(request.browserRequestId) !== request.nativeRequest.id) {
          return;
        }
        pendingNativeRequestIDs.delete(request.browserRequestId);
        if (nativeResponse?.ok) {
          await proxyApi.completeGetRequest({
            requestId: request.browserRequestId,
            responseJson: JSON.stringify(completeGetResponseFromNative(nativeResponse)),
          });
        } else {
          await completeError(request.browserRequestId, browserErrorFromNative(nativeResponse));
        }
      } catch (error) {
        if (pendingNativeRequestIDs.get(request.browserRequestId) !== request.nativeRequest.id) {
          return;
        }
        pendingNativeRequestIDs.delete(request.browserRequestId);
        await completeError(request.browserRequestId, error);
      }
    }

    function handleRequestCanceled(requestId) {
      const browserRequestId = Number.isInteger(requestId) ? requestId : requestId?.requestId;
      const nativeRequestId = pendingNativeRequestIDs.get(browserRequestId);
      if (!nativeRequestId) {
        return;
      }
      pendingNativeRequestIDs.delete(browserRequestId);
      void cancelNativeRequest(nativeRequestId);
    }

    function registerListeners() {
      if (!supported() || listenersRegistered) {
        return;
      }
      proxyApi.onGetRequest.addListener(handleGetRequest);
      proxyApi.onRequestCanceled.addListener(handleRequestCanceled);
      listenersRegistered = true;
    }

    function initialize() {
      registerListeners();
      if (initializePromise) {
        return initializePromise;
      }
      initializePromise = (async () => {
        if (!supported()) {
          initialized = true;
          return status();
        }
        enabled = (await sessionState.getEnabled()) === true;
        if (!enabled) {
          try {
            await proxyApi.detach();
          } catch {
            // Detach commonly reports an error when no proxy is attached. The
            // disabled state is still authoritative for this browser session.
          }
        }
        initialized = true;
        return status();
      })();
      return initializePromise;
    }

    async function enable() {
      await initialize();
      if (enabled) {
        return status();
      }
      if (!supported()) {
        throw new ProxyRequestError("proxy_unavailable", "Chrome WebAuthenticationProxy is unavailable.");
      }
      await proxyApi.attach();
      try {
        await sessionState.setEnabled(true);
        enabled = true;
      } catch (error) {
        try { await proxyApi.detach(); } catch {}
        throw error;
      }
      return status();
    }

    async function disable() {
      await initialize();
      const pending = [...pendingNativeRequestIDs.values()];
      pendingNativeRequestIDs.clear();
      await Promise.allSettled(pending.map(cancelNativeRequest));
      await sessionState.setEnabled(false);
      const wasEnabled = enabled;
      enabled = false;
      if (wasEnabled && supported()) {
        await proxyApi.detach();
      }
      return status();
    }

    function status() {
      return { supported: supported(), enabled, initialized, pendingRequests: pendingNativeRequestIDs.size };
    }

    registerListeners();
    return { initialize, enable, disable, status, handleGetRequest, handleRequestCanceled };
  }

  return {
    ASSERT_TYPE,
    ProxyRequestError,
    buildNativeAssertionRequest,
    buildClientDataJSON,
    completeGetResponseFromNative,
    browserErrorFromNative,
    createController,
  };
});
