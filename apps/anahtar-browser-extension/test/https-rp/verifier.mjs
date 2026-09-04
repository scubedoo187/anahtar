import crypto from "node:crypto";

const BASE64URL = /^[A-Za-z0-9_-]+$/;

export function decodeBase64Url(value, field, maxBytes = 64 * 1024) {
  if (typeof value !== "string" || !value || !BASE64URL.test(value)) {
    throw new Error(`${field} is not unpadded base64url`);
  }
  const decoded = Buffer.from(value, "base64url");
  if (decoded.length === 0 || decoded.length > maxBytes || decoded.toString("base64url") !== value) {
    throw new Error(`${field} is invalid or oversized`);
  }
  return decoded;
}

export function publicKeyFromSec1(publicKey) {
  const point = decodeBase64Url(publicKey, "publicKey", 65);
  if (point.length !== 65 || point[0] !== 0x04) {
    throw new Error("publicKey must be an uncompressed P-256 point");
  }
  return crypto.createPublicKey({
    key: {
      kty: "EC",
      crv: "P-256",
      x: point.subarray(1, 33).toString("base64url"),
      y: point.subarray(33, 65).toString("base64url"),
    },
    format: "jwk",
  });
}

export function verifyAssertion({ credential, expected, challenge }) {
  if (!credential || typeof credential !== "object" || credential.type !== "public-key") {
    throw new Error("credential is not a public-key credential");
  }
  if (credential.id !== expected.credentialId || credential.rawId !== expected.credentialId) {
    throw new Error("credential ID mismatch");
  }
  if (credential.clientExtensionResults == null || Object.keys(credential.clientExtensionResults).length !== 0) {
    throw new Error("unexpected client extension results");
  }

  const authenticatorData = decodeBase64Url(credential.response?.authenticatorData, "authenticatorData");
  const clientDataBytes = decodeBase64Url(credential.response?.clientDataJSON, "clientDataJSON");
  const signature = decodeBase64Url(credential.response?.signature, "signature");
  if (authenticatorData.length !== 37) {
    throw new Error("unexpected authenticatorData length");
  }

  let clientData;
  try {
    clientData = JSON.parse(clientDataBytes.toString("utf8"));
  } catch {
    throw new Error("clientDataJSON is malformed");
  }
  if (clientData.type !== "webauthn.get") {
    throw new Error("clientDataJSON type mismatch");
  }
  if (clientData.challenge !== challenge) {
    throw new Error("clientDataJSON challenge mismatch");
  }
  if (clientData.origin !== expected.origin || clientData.crossOrigin !== false) {
    throw new Error("clientDataJSON origin mismatch");
  }

  const rpIdHash = crypto.createHash("sha256").update(expected.rpId, "utf8").digest();
  if (!crypto.timingSafeEqual(authenticatorData.subarray(0, 32), rpIdHash)) {
    throw new Error("authenticatorData RP ID hash mismatch");
  }
  const flags = authenticatorData[32];
  if ((flags & 0x01) === 0) {
    throw new Error("user-presence flag is missing");
  }
  if ((flags & 0x04) !== 0) {
    throw new Error("unexpected user-verification flag");
  }
  const signatureCounter = authenticatorData.readUInt32BE(33);
  if (signatureCounter === 0) {
    throw new Error("signature counter did not advance");
  }

  const clientDataHash = crypto.createHash("sha256").update(clientDataBytes).digest();
  const signedData = Buffer.concat([authenticatorData, clientDataHash]);
  const publicKey = publicKeyFromSec1(expected.publicKey);
  if (!crypto.verify("sha256", signedData, publicKey, signature)) {
    throw new Error("ES256 signature verification failed");
  }

  return { verified: true, signatureCounter, flags };
}
