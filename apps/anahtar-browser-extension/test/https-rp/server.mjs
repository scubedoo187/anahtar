import crypto from "node:crypto";
import fs from "node:fs";
import https from "node:https";
import path from "node:path";
import process from "node:process";
import { fileURLToPath } from "node:url";
import { verifyAssertion } from "./verifier.mjs";

const directory = path.dirname(fileURLToPath(import.meta.url));
const port = Number(process.env.ANAHTAR_FIXTURE_PORT ?? "8443");
const metadataPath = process.env.ANAHTAR_FIXTURE_METADATA ?? "/tmp/anahtar-webauthn-fixture.json";
const certificatePath = process.env.ANAHTAR_FIXTURE_CERT ?? path.join(directory, "generated", "certificate.pem");
const keyPath = process.env.ANAHTAR_FIXTURE_KEY ?? path.join(directory, "generated", "private-key.pem");
const expected = JSON.parse(fs.readFileSync(metadataPath, "utf8"));
const issuedChallenges = new Map();

if (expected.origin !== `https://passkey.test:${port}` || expected.rpId !== "passkey.test") {
  throw new Error("fixture metadata origin/RP does not match the fixed HTTPS fixture");
}

function sendJson(response, status, body) {
  const payload = Buffer.from(JSON.stringify(body));
  response.writeHead(status, {
    "content-type": "application/json; charset=utf-8",
    "content-length": payload.length,
    "cache-control": "no-store",
    "x-content-type-options": "nosniff",
  });
  response.end(payload);
}

function sendStatic(response, name, contentType) {
  const payload = fs.readFileSync(path.join(directory, "public", name));
  response.writeHead(200, {
    "content-type": contentType,
    "content-length": payload.length,
    "cache-control": "no-store",
    "content-security-policy": "default-src 'self'; script-src 'self'; connect-src 'self'; object-src 'none'; base-uri 'none'; frame-ancestors 'none'",
    "referrer-policy": "no-referrer",
    "x-content-type-options": "nosniff",
  });
  response.end(payload);
}

async function readJson(request) {
  const chunks = [];
  let size = 0;
  for await (const chunk of request) {
    size += chunk.length;
    if (size > 128 * 1024) {
      throw new Error("request body is too large");
    }
    chunks.push(chunk);
  }
  return JSON.parse(Buffer.concat(chunks).toString("utf8"));
}

const server = https.createServer({
  cert: fs.readFileSync(certificatePath),
  key: fs.readFileSync(keyPath),
  minVersion: "TLSv1.2",
}, async (request, response) => {
  try {
    const url = new URL(request.url, expected.origin);
    if (request.method === "GET" && url.pathname === "/") {
      sendStatic(response, "index.html", "text/html; charset=utf-8");
      return;
    }
    if (request.method === "GET" && url.pathname === "/app.js") {
      sendStatic(response, "app.js", "text/javascript; charset=utf-8");
      return;
    }
    if (request.method === "POST" && url.pathname === "/challenge") {
      const challenge = crypto.randomBytes(32).toString("base64url");
      issuedChallenges.set(challenge, Date.now() + 5 * 60 * 1000);
      sendJson(response, 200, {
        challenge,
        rpId: expected.rpId,
        credentialId: expected.credentialId,
      });
      return;
    }
    if (request.method === "POST" && url.pathname === "/verify") {
      const body = await readJson(request);
      const expiry = issuedChallenges.get(body.challenge);
      issuedChallenges.delete(body.challenge);
      if (!expiry || expiry < Date.now()) {
        throw new Error("challenge is unknown, expired, or already consumed");
      }
      const result = verifyAssertion({ credential: body.credential, expected, challenge: body.challenge });
      sendJson(response, 200, result);
      return;
    }
    sendJson(response, 404, { verified: false, error: "not_found" });
  } catch (error) {
    sendJson(response, 400, { verified: false, error: error.message });
  }
});

server.listen(port, "127.0.0.1", () => {
  console.log(`Anahtar HTTPS RP fixture listening at ${expected.origin}`);
});

for (const signal of ["SIGINT", "SIGTERM"]) {
  process.on(signal, () => server.close(() => process.exit(0)));
}
