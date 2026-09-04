#!/usr/bin/env node
/* Development-only native messaging framed-message harness. */

const { spawn } = require("node:child_process");
const path = require("node:path");
const crypto = require("node:crypto");

function parseArgs(argv) {
  const args = {
    host: path.resolve(process.cwd(), "target/release/anahtar-native-host"),
    rpId: "example.com",
    origin: "https://example.com",
    challenge: "Y2hhbGxlbmdl",
    credentialId: undefined,
    includeClientData: true,
  };

  for (let i = 2; i < argv.length; i += 1) {
    const arg = argv[i];
    switch (arg) {
      case "--host":
        args.host = argv[++i];
        break;
      case "--rp-id":
        args.rpId = argv[++i];
        break;
      case "--origin":
        args.origin = argv[++i];
        break;
      case "--challenge":
        args.challenge = argv[++i];
        break;
      case "--credential-id":
        args.credentialId = argv[++i];
        break;
      case "--no-client-data":
        args.includeClientData = false;
        break;
      case "-h":
      case "--help":
        usage();
        process.exit(0);
        break;
      default:
        throw new Error(`Unknown argument: ${arg}`);
    }
  }
  return args;
}

function usage() {
  console.log(`Usage: send-native-message.js [options]\n\nOptions:\n  --host PATH             Path to anahtar-native-host (default: target/release/anahtar-native-host)\n  --rp-id RP              RP ID (default: example.com)\n  --origin ORIGIN         Origin (default: https://example.com)\n  --challenge VALUE       Base64url challenge (default: Y2hhbGxlbmdl)\n  --credential-id VALUE   Optional credential id\n  --no-client-data        Omit generated clientDataJSON\n`);
}

function buildRequest(args) {
  const params = {
    rpId: args.rpId,
    origin: args.origin,
    challenge: args.challenge,
  };
  if (args.credentialId) {
    params.credentialId = args.credentialId;
  }
  if (args.includeClientData) {
    params.clientDataJSON = JSON.stringify({
      type: "webauthn.get",
      challenge: args.challenge,
      origin: args.origin,
    });
  }
  return {
    id: crypto.randomUUID(),
    type: "anahtar.passkey.assert",
    params,
  };
}

function frame(json) {
  const payload = Buffer.from(JSON.stringify(json), "utf8");
  const header = Buffer.alloc(4);
  header.writeUInt32LE(payload.length, 0);
  return Buffer.concat([header, payload]);
}

function parseFrames(buffer) {
  if (buffer.length < 4) {
    return [];
  }
  const len = buffer.readUInt32LE(0);
  if (buffer.length < 4 + len) {
    return [];
  }
  const payload = buffer.subarray(4, 4 + len);
  return [JSON.parse(payload.toString("utf8"))];
}

async function main() {
  const args = parseArgs(process.argv);
  const request = buildRequest(args);
  const child = spawn(args.host, [], { stdio: ["pipe", "pipe", "inherit"] });

  const chunks = [];
  child.stdout.on("data", (chunk) => {
    chunks.push(chunk);
  });

  child.stdin.write(frame(request));
  child.stdin.end();

  const code = await new Promise((resolve) => {
    child.on("close", resolve);
  });
  const buffer = Buffer.concat(chunks);
  const responses = parseFrames(buffer);
  console.log(JSON.stringify({ exitCode: code, request, responses }, null, 2));
  if (responses[0]?.ok === false) {
    process.exitCode = 1;
  }
}

main().catch((error) => {
  console.error(error.message);
  process.exit(1);
});
