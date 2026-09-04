# Privacy-safe diagnostics schema

Anahtar's native alpha exposes this to users as `File > Copy Support Information`. Internally, the schema remains a fixed privacy-safe allowlist:

```json
{
  "schemaVersion": 1,
  "appVersion": "0.1.0",
  "buildVersion": "0.1.0",
  "platform": "Version 26.4 (Build 25E246)",
  "architecture": "arm64",
  "sessionState": "locked",
  "passkeyTransportState": "inactive",
  "lastErrorKind": "transport_unavailable",
  "features": {
    "passkeys": true,
    "chromeWebAuthnProxy": true,
    "productionXpc": false,
    "signedDistribution": false
  }
}
```

`lastErrorKind` is omitted when no reviewed coarse error kind is available. Transport is either `inactive` or `development_loopback`; it does not identify callers or requests.

The export must never include vault or recent-vault paths, key-file paths or contents, passwords, entry/group/title/username data, RP ID, origin, request ID, session token, challenge, clientDataJSON, credential ID, authenticator data, signature, or user handle. Arbitrary localized error text is also excluded. `AnahtarDiagnosticsHarness` protects this allowlist and checks secret sentinels.
