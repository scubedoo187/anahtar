import assert from "node:assert/strict";
import crypto from "node:crypto";
import test from "node:test";
import { verifyAssertion } from "./verifier.mjs";

function fixture() {
  const { privateKey, publicKey } = crypto.generateKeyPairSync("ec", { namedCurve: "prime256v1" });
  const jwk = publicKey.export({ format: "jwk" });
  const sec1 = Buffer.concat([
    Buffer.from([0x04]),
    Buffer.from(jwk.x, "base64url"),
    Buffer.from(jwk.y, "base64url"),
  ]).toString("base64url");
  const expected = {
    rpId: "passkey.test",
    origin: "https://passkey.test:8443",
    credentialId: "Y3JlZGVudGlhbA",
    publicKey: sec1,
  };
  const challenge = "Y2hhbGxlbmdl";
  const clientDataJSON = Buffer.from(JSON.stringify({
    type: "webauthn.get",
    challenge,
    origin: expected.origin,
    crossOrigin: false,
  }));
  const authenticatorData = Buffer.alloc(37);
  crypto.createHash("sha256").update(expected.rpId).digest().copy(authenticatorData, 0);
  authenticatorData[32] = 0x01;
  authenticatorData.writeUInt32BE(7, 33);
  const signedData = Buffer.concat([
    authenticatorData,
    crypto.createHash("sha256").update(clientDataJSON).digest(),
  ]);
  const signature = crypto.sign("sha256", signedData, privateKey);
  const credential = {
    id: expected.credentialId,
    rawId: expected.credentialId,
    type: "public-key",
    response: {
      authenticatorData: authenticatorData.toString("base64url"),
      clientDataJSON: clientDataJSON.toString("base64url"),
      signature: signature.toString("base64url"),
    },
    clientExtensionResults: {},
  };
  return { expected, challenge, credential };
}

test("verifies an exact RP/origin ES256 assertion", () => {
  const value = fixture();
  assert.deepEqual(verifyAssertion(value), { verified: true, signatureCounter: 7, flags: 1 });
});

test("rejects changed challenge, RP hash, and signature", () => {
  const challengeMismatch = fixture();
  assert.throws(
    () => verifyAssertion({ ...challengeMismatch, challenge: "b3RoZXI" }),
    /challenge mismatch/,
  );

  const rpMismatch = fixture();
  assert.throws(
    () => verifyAssertion({ ...rpMismatch, expected: { ...rpMismatch.expected, rpId: "other.test" } }),
    /RP ID hash mismatch/,
  );

  const signatureMismatch = fixture();
  signatureMismatch.credential.response.signature = Buffer.from("invalid").toString("base64url");
  assert.throws(() => verifyAssertion(signatureMismatch), /signature verification failed/);
});

test("requires user presence and a positive persisted counter", () => {
  const noPresence = fixture();
  const authData = Buffer.from(noPresence.credential.response.authenticatorData, "base64url");
  authData[32] = 0;
  noPresence.credential.response.authenticatorData = authData.toString("base64url");
  assert.throws(() => verifyAssertion(noPresence), /user-presence flag/);

  const zeroCounter = fixture();
  const zeroData = Buffer.from(zeroCounter.credential.response.authenticatorData, "base64url");
  zeroData.writeUInt32BE(0, 33);
  zeroCounter.credential.response.authenticatorData = zeroData.toString("base64url");
  assert.throws(() => verifyAssertion(zeroCounter), /counter did not advance/);
});
