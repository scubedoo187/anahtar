use serde::{Deserialize, Serialize};
use std::fs;
use std::io::{self, Read, Write};
use std::net::TcpStream;
use std::path::PathBuf;
use std::time::{Duration, Instant};
use thiserror::Error;
use url::Url;

const MAX_NATIVE_MESSAGE_BYTES: u32 = 1024 * 1024;
const MAX_CLIENT_DATA_JSON_BYTES: usize = 64 * 1024;
const DEFAULT_APP_ADDR: &str = "127.0.0.1:47683";
const ASSERT_TYPE: &str = "anahtar.passkey.assert";
// Anahtar closes its approval sheet at five minutes. Retain a short delivery
// reserve so its structured timeout response wins over this transport fallback.
const APP_RESPONSE_TIMEOUT: Duration = Duration::from_secs(5 * 60 + 15);
const SESSION_DESCRIPTOR_VERSION: u8 = 1;
const SESSION_DESCRIPTOR_FILE_NAME: &str = "passkey-session.json";

#[derive(Debug, Error)]
enum HostError {
    #[error("I/O error: {0}")]
    Io(#[from] io::Error),
    #[error("invalid native message frame")]
    InvalidFrame,
    #[error("native message is too large")]
    OversizedFrame,
    #[error("invalid request: {0}")]
    InvalidRequest(String),
    #[error("invalid JSON: {0}")]
    InvalidJson(#[from] serde_json::Error),
    #[error("app session unavailable")]
    AppUnavailable,
    #[error("passkey approval timed out")]
    ApprovalTimeout,
}

type Result<T> = std::result::Result<T, HostError>;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
struct HostRequest {
    id: String,
    #[serde(rename = "type")]
    message_type: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    params: Option<PasskeyAssertParams>,
    #[serde(rename = "requestId", default, skip_serializing_if = "Option::is_none")]
    request_id: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct PasskeyAssertParams {
    rp_id: String,
    origin: String,
    challenge: String,
    credential_id: Option<String>,
    #[serde(rename = "clientDataJSON")]
    client_data_json: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
struct AppResponse {
    id: String,
    ok: bool,
    data: Option<serde_json::Value>,
    error: Option<ResponseError>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
struct ResponseError {
    kind: String,
    message: String,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct AppSessionDescriptor {
    version: u8,
    token: String,
}

#[derive(Serialize)]
struct AppIpcRequest<'a> {
    #[serde(flatten)]
    request: &'a HostRequest,
    #[serde(rename = "sessionToken")]
    session_token: &'a str,
}

fn main() {
    if let Err(error) = run_native_host(io::stdin(), io::stdout()) {
        let fallback = AppResponse {
            id: "unknown".to_string(),
            ok: false,
            data: None,
            error: Some(ResponseError {
                kind: "host_error".to_string(),
                message: error.to_string(),
            }),
        };
        let _ = write_native_message(io::stdout(), &fallback);
    }
}

fn run_native_host(mut input: impl Read, mut output: impl Write) -> Result<()> {
    loop {
        let Some(bytes) = read_native_message(&mut input)? else {
            return Ok(());
        };
        let response = handle_message_bytes(&bytes);
        write_native_message(&mut output, &response)?;
    }
}

fn handle_message_bytes(bytes: &[u8]) -> AppResponse {
    match parse_and_validate_request(bytes).and_then(forward_to_app) {
        Ok(response) => response,
        Err(error) => AppResponse {
            id: request_id_from_bytes(bytes).unwrap_or_else(|| "unknown".to_string()),
            ok: false,
            data: None,
            error: Some(ResponseError {
                kind: error_kind(&error).to_string(),
                message: error.to_string(),
            }),
        },
    }
}

fn parse_and_validate_request(bytes: &[u8]) -> Result<HostRequest> {
    let request: HostRequest = serde_json::from_slice(bytes)?;
    validate_request(&request)?;
    Ok(request)
}

fn validate_request(request: &HostRequest) -> Result<()> {
    validate_request_id(&request.id)?;
    match request.message_type.as_str() {
        ASSERT_TYPE => validate_assert_request(request),
        "anahtar.passkey.cancel" => {
            if request.params.is_some() {
                return Err(HostError::InvalidRequest(
                    "cancellation must not include assertion parameters".to_string(),
                ));
            }
            let request_id = request.request_id.as_deref().ok_or_else(|| {
                HostError::InvalidRequest("cancellation requestId is required".to_string())
            })?;
            validate_request_id(request_id)
        }
        _ => Err(HostError::InvalidRequest(
            "unsupported message type".to_string(),
        )),
    }
}

fn validate_assert_request(request: &HostRequest) -> Result<()> {
    if request.request_id.is_some() {
        return Err(HostError::InvalidRequest(
            "assertion must not include cancellation requestId".to_string(),
        ));
    }
    let params = request.params.as_ref().ok_or_else(|| {
        HostError::InvalidRequest("assertion parameters are required".to_string())
    })?;
    validate_rp_id(&params.rp_id)?;
    validate_origin(&params.origin, &params.rp_id)?;
    validate_base64url_like(&params.challenge, "challenge")?;
    if let Some(credential_id) = params.credential_id.as_deref() {
        validate_base64url_like(credential_id, "credentialId")?;
    }
    if let Some(client_data_json) = params.client_data_json.as_deref() {
        if client_data_json.len() > MAX_CLIENT_DATA_JSON_BYTES {
            return Err(HostError::InvalidRequest(
                "clientDataJSON is too large".to_string(),
            ));
        }
        let value: serde_json::Value = serde_json::from_str(client_data_json)?;
        if value.get("type").and_then(|value| value.as_str()) != Some("webauthn.get") {
            return Err(HostError::InvalidRequest(
                "clientDataJSON type mismatch".to_string(),
            ));
        }
        if value.get("origin").and_then(|value| value.as_str()) != Some(params.origin.as_str()) {
            return Err(HostError::InvalidRequest(
                "clientDataJSON origin mismatch".to_string(),
            ));
        }
        if value.get("challenge").and_then(|value| value.as_str())
            != Some(params.challenge.as_str())
        {
            return Err(HostError::InvalidRequest(
                "clientDataJSON challenge mismatch".to_string(),
            ));
        }
    }
    Ok(())
}

fn validate_request_id(id: &str) -> Result<()> {
    let valid = !id.is_empty()
        && id.len() <= 128
        && id
            .chars()
            .all(|ch| ch.is_ascii_alphanumeric() || matches!(ch, '-' | '_' | '.'));
    if valid {
        Ok(())
    } else {
        Err(HostError::InvalidRequest("invalid request id".to_string()))
    }
}

fn validate_rp_id(rp_id: &str) -> Result<()> {
    let valid = !rp_id.is_empty()
        && rp_id.len() <= 253
        && !rp_id.contains("://")
        && !rp_id.contains('/')
        && !rp_id.contains('?')
        && !rp_id.contains('#')
        && !rp_id.contains(':')
        && !rp_id.chars().any(char::is_whitespace)
        && rp_id == rp_id.trim().trim_end_matches('.')
        && rp_id == rp_id.to_lowercase();
    if valid {
        Ok(())
    } else {
        Err(HostError::InvalidRequest("invalid rpId".to_string()))
    }
}

fn validate_origin(origin: &str, rp_id: &str) -> Result<()> {
    let parsed =
        Url::parse(origin).map_err(|_| HostError::InvalidRequest("invalid origin".to_string()))?;
    if parsed.scheme() != "https"
        || !parsed.username().is_empty()
        || parsed.password().is_some()
        || parsed.path() != "/"
        || parsed.query().is_some()
        || parsed.fragment().is_some()
    {
        return Err(HostError::InvalidRequest("invalid origin".to_string()));
    }
    let Some(host) = parsed.host_str() else {
        return Err(HostError::InvalidRequest("invalid origin host".to_string()));
    };
    if !host.trim_end_matches('.').eq_ignore_ascii_case(rp_id) {
        return Err(HostError::InvalidRequest(
            "origin/rpId mismatch".to_string(),
        ));
    }
    Ok(())
}

fn validate_base64url_like(value: &str, field: &str) -> Result<()> {
    let valid = !value.is_empty()
        && value.len() <= 8192
        && !value.contains('=')
        && value
            .chars()
            .all(|ch| ch.is_ascii_alphanumeric() || matches!(ch, '-' | '_'));
    if valid {
        Ok(())
    } else {
        Err(HostError::InvalidRequest(format!("invalid {field}")))
    }
}

fn forward_to_app(request: HostRequest) -> Result<AppResponse> {
    let session_token = load_app_session_token()?;
    let addr =
        std::env::var("ANAHTAR_PASSKEY_APP_ADDR").unwrap_or_else(|_| DEFAULT_APP_ADDR.to_string());
    let mut stream = TcpStream::connect(addr).map_err(|_| HostError::AppUnavailable)?;
    stream.set_read_timeout(Some(Duration::from_millis(250)))?;
    stream.set_write_timeout(Some(Duration::from_secs(5)))?;
    serde_json::to_writer(
        &mut stream,
        &AppIpcRequest {
            request: &request,
            session_token: &session_token,
        },
    )?;
    stream.write_all(b"\n")?;
    stream.flush()?;

    let mut response_bytes = Vec::new();
    let mut byte = [0_u8; 1];
    let deadline = Instant::now() + APP_RESPONSE_TIMEOUT;
    loop {
        match stream.read(&mut byte) {
            Ok(0) => break,
            Ok(_) if byte[0] == b'\n' => break,
            Ok(_) => {
                response_bytes.push(byte[0]);
                if response_bytes.len() > MAX_NATIVE_MESSAGE_BYTES as usize {
                    return Err(HostError::OversizedFrame);
                }
            }
            Err(error)
                if matches!(
                    error.kind(),
                    io::ErrorKind::WouldBlock | io::ErrorKind::TimedOut
                ) || error.raw_os_error() == Some(35) =>
            {
                if Instant::now() >= deadline {
                    return Err(HostError::ApprovalTimeout);
                }
                continue;
            }
            Err(error) => return Err(error.into()),
        }
    }
    if response_bytes.is_empty() {
        return Err(HostError::AppUnavailable);
    }
    let response: AppResponse = serde_json::from_slice(&response_bytes)?;
    Ok(response)
}

fn app_session_descriptor_path() -> PathBuf {
    if let Some(path) = std::env::var_os("ANAHTAR_PASSKEY_SESSION_FILE") {
        return PathBuf::from(path);
    }
    let home = std::env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_else(std::env::temp_dir);
    home.join("Library")
        .join("Application Support")
        .join("Anahtar")
        .join(SESSION_DESCRIPTOR_FILE_NAME)
}

fn load_app_session_token() -> Result<String> {
    let path = app_session_descriptor_path();
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;

        // Do not follow a descriptor symlink or accept a descriptor readable by
        // group/other users. The app creates a regular 0600 file on every unlock.
        let metadata = fs::symlink_metadata(&path).map_err(|_| HostError::AppUnavailable)?;
        if !metadata.file_type().is_file() || metadata.mode() & 0o077 != 0 {
            return Err(HostError::AppUnavailable);
        }
    }
    let contents = fs::read(path).map_err(|_| HostError::AppUnavailable)?;
    let descriptor: AppSessionDescriptor =
        serde_json::from_slice(&contents).map_err(|_| HostError::AppUnavailable)?;
    let valid_token = descriptor.version == SESSION_DESCRIPTOR_VERSION
        && descriptor.token.len() == 43
        && descriptor
            .token
            .chars()
            .all(|ch| ch.is_ascii_alphanumeric() || matches!(ch, '-' | '_'));
    if valid_token {
        Ok(descriptor.token)
    } else {
        Err(HostError::AppUnavailable)
    }
}

fn read_native_message(input: &mut impl Read) -> Result<Option<Vec<u8>>> {
    let mut len_bytes = [0_u8; 4];
    match input.read_exact(&mut len_bytes) {
        Ok(()) => {}
        Err(error) if error.kind() == io::ErrorKind::UnexpectedEof => return Ok(None),
        Err(error) => return Err(error.into()),
    }
    let len = u32::from_le_bytes(len_bytes);
    if len == 0 {
        return Err(HostError::InvalidFrame);
    }
    if len > MAX_NATIVE_MESSAGE_BYTES {
        return Err(HostError::OversizedFrame);
    }
    let mut bytes = vec![0_u8; len as usize];
    input.read_exact(&mut bytes)?;
    Ok(Some(bytes))
}

fn write_native_message(mut output: impl Write, response: &AppResponse) -> Result<()> {
    let bytes = serde_json::to_vec(response)?;
    if bytes.len() > MAX_NATIVE_MESSAGE_BYTES as usize {
        return Err(HostError::OversizedFrame);
    }
    output.write_all(&(bytes.len() as u32).to_le_bytes())?;
    output.write_all(&bytes)?;
    output.flush()?;
    Ok(())
}

fn request_id_from_bytes(bytes: &[u8]) -> Option<String> {
    serde_json::from_slice::<serde_json::Value>(bytes)
        .ok()
        .and_then(|value| {
            value
                .get("id")
                .and_then(|id| id.as_str())
                .map(str::to_string)
        })
}

fn error_kind(error: &HostError) -> &'static str {
    match error {
        HostError::Io(_) => "io_error",
        HostError::InvalidFrame => "invalid_frame",
        HostError::OversizedFrame => "oversized_frame",
        HostError::InvalidRequest(_) => "invalid_request",
        HostError::InvalidJson(_) => "invalid_json",
        HostError::AppUnavailable => "app_unavailable",
        HostError::ApprovalTimeout => "approval_timeout",
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::net::TcpListener;
    #[cfg(unix)]
    use std::os::unix::fs::PermissionsExt;
    use std::sync::{Mutex, OnceLock};
    use std::thread;

    fn env_lock() -> std::sync::MutexGuard<'static, ()> {
        static LOCK: OnceLock<Mutex<()>> = OnceLock::new();
        LOCK.get_or_init(|| Mutex::new(())).lock().unwrap()
    }

    fn install_test_session_descriptor() -> PathBuf {
        let path = std::env::temp_dir().join(format!(
            "anahtar-native-host-test-session-{}.json",
            std::process::id()
        ));
        fs::write(
            &path,
            serde_json::json!({
                "version": SESSION_DESCRIPTOR_VERSION,
                "token": "a".repeat(43),
            })
            .to_string(),
        )
        .unwrap();
        #[cfg(unix)]
        fs::set_permissions(&path, fs::Permissions::from_mode(0o600)).unwrap();
        std::env::set_var("ANAHTAR_PASSKEY_SESSION_FILE", &path);
        path
    }

    fn clear_test_session_descriptor(path: PathBuf) {
        std::env::remove_var("ANAHTAR_PASSKEY_SESSION_FILE");
        let _ = fs::remove_file(path);
    }

    fn valid_request_json() -> Vec<u8> {
        serde_json::json!({
            "id": "req-1",
            "type": ASSERT_TYPE,
            "params": {
                "rpId": "example.com",
                "origin": "https://example.com",
                "challenge": "Y2hhbGxlbmdl",
                "credentialId": "Y3JlZA",
                "clientDataJSON": serde_json::json!({
                    "type": "webauthn.get",
                    "origin": "https://example.com",
                    "challenge": "Y2hhbGxlbmdl"
                }).to_string()
            }
        })
        .to_string()
        .into_bytes()
    }

    fn valid_cancel_request_json() -> Vec<u8> {
        serde_json::json!({
            "id": "cancel-1",
            "type": "anahtar.passkey.cancel",
            "requestId": "req-1"
        })
        .to_string()
        .into_bytes()
    }

    #[test]
    fn validates_assert_request() {
        let request = parse_and_validate_request(&valid_request_json()).unwrap();
        assert_eq!(request.id, "req-1");
        assert_eq!(request.params.unwrap().rp_id, "example.com");
    }

    #[test]
    fn validates_cancellation_request() {
        let request = parse_and_validate_request(&valid_cancel_request_json()).unwrap();
        assert_eq!(request.id, "cancel-1");
        assert_eq!(request.request_id.as_deref(), Some("req-1"));
        assert!(request.params.is_none());
    }

    #[test]
    fn rejects_bad_origin_and_client_data_mismatch() {
        let mut value: serde_json::Value = serde_json::from_slice(&valid_request_json()).unwrap();
        value["params"]["origin"] = serde_json::json!("http://example.com");
        assert!(parse_and_validate_request(value.to_string().as_bytes()).is_err());

        let mut value: serde_json::Value = serde_json::from_slice(&valid_request_json()).unwrap();
        value["params"]["clientDataJSON"] = serde_json::json!(serde_json::json!({
            "type": "webauthn.get",
            "origin": "https://example.com",
            "challenge": "other"
        })
        .to_string());
        assert!(parse_and_validate_request(value.to_string().as_bytes()).is_err());
    }

    #[test]
    fn framed_message_round_trip() {
        let response = AppResponse {
            id: "req-1".to_string(),
            ok: false,
            data: None,
            error: Some(ResponseError {
                kind: "cancelled".to_string(),
                message: "cancelled".to_string(),
            }),
        };
        let mut out = Vec::new();
        write_native_message(&mut out, &response).unwrap();
        let decoded = read_native_message(&mut out.as_slice()).unwrap().unwrap();
        let parsed: AppResponse = serde_json::from_slice(&decoded).unwrap();
        assert_eq!(parsed, response);
    }

    #[test]
    fn rejects_oversized_frame() {
        let mut frame = (MAX_NATIVE_MESSAGE_BYTES + 1).to_le_bytes().to_vec();
        frame.extend_from_slice(b"{}");
        assert!(matches!(
            read_native_message(&mut frame.as_slice()),
            Err(HostError::OversizedFrame)
        ));
    }

    #[test]
    fn returns_app_unavailable_when_no_session_is_listening() {
        let _guard = env_lock();
        let session_file = install_test_session_descriptor();
        std::env::set_var("ANAHTAR_PASSKEY_APP_ADDR", "127.0.0.1:9");
        let response = handle_message_bytes(&valid_request_json());
        assert!(!response.ok);
        assert_eq!(response.error.unwrap().kind, "app_unavailable");
        std::env::remove_var("ANAHTAR_PASSKEY_APP_ADDR");
        clear_test_session_descriptor(session_file);
    }

    #[cfg(unix)]
    #[test]
    fn rejects_insecure_or_symlinked_session_descriptor() {
        let _guard = env_lock();
        let path = install_test_session_descriptor();
        fs::set_permissions(&path, fs::Permissions::from_mode(0o644)).unwrap();
        let insecure = handle_message_bytes(&valid_request_json());
        assert_eq!(insecure.error.unwrap().kind, "app_unavailable");

        fs::set_permissions(&path, fs::Permissions::from_mode(0o600)).unwrap();
        let symlink_path = std::env::temp_dir().join(format!(
            "anahtar-native-host-session-link-{}.json",
            std::process::id()
        ));
        std::os::unix::fs::symlink(&path, &symlink_path).unwrap();
        std::env::set_var("ANAHTAR_PASSKEY_SESSION_FILE", &symlink_path);
        let symlinked = handle_message_bytes(&valid_request_json());
        assert_eq!(symlinked.error.unwrap().kind, "app_unavailable");
        std::env::set_var("ANAHTAR_PASSKEY_SESSION_FILE", &path);
        let _ = fs::remove_file(symlink_path);
        clear_test_session_descriptor(path);
    }

    #[test]
    fn rejects_missing_or_malformed_session_descriptor() {
        let _guard = env_lock();
        let path = std::env::temp_dir().join(format!(
            "anahtar-native-host-invalid-session-{}.json",
            std::process::id()
        ));
        std::env::set_var("ANAHTAR_PASSKEY_SESSION_FILE", &path);
        let missing = handle_message_bytes(&valid_request_json());
        assert_eq!(missing.error.unwrap().kind, "app_unavailable");

        fs::write(&path, r#"{"version":1,"token":"short"}"#).unwrap();
        let malformed = handle_message_bytes(&valid_request_json());
        assert_eq!(malformed.error.unwrap().kind, "app_unavailable");
        std::env::remove_var("ANAHTAR_PASSKEY_SESSION_FILE");
        let _ = fs::remove_file(path);
    }

    #[test]
    fn forwards_to_mock_app_and_returns_success() {
        let _guard = env_lock();
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let handle = thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            let mut request = Vec::new();
            let mut byte = [0_u8; 1];
            while stream.read(&mut byte).unwrap() == 1 {
                if byte[0] == b'\n' {
                    break;
                }
                request.push(byte[0]);
            }
            let request: serde_json::Value = serde_json::from_slice(&request).unwrap();
            assert_eq!(request["sessionToken"], "a".repeat(43));
            let response = AppResponse {
                id: request["id"].as_str().unwrap().to_string(),
                ok: true,
                data: Some(serde_json::json!({
                    "credentialId": "Y3JlZA",
                    "authenticatorData": "YXV0aA",
                    "clientDataJSON": request["params"]["clientDataJSON"].clone(),
                    "signature": "c2ln",
                    "userHandle": null,
                    "signatureCounter": 1
                })),
                error: None,
            };
            serde_json::to_writer(&mut stream, &response).unwrap();
            stream.write_all(b"\n").unwrap();
        });

        let session_file = install_test_session_descriptor();
        std::env::set_var("ANAHTAR_PASSKEY_APP_ADDR", addr.to_string());
        let response = handle_message_bytes(&valid_request_json());
        std::env::remove_var("ANAHTAR_PASSKEY_APP_ADDR");
        clear_test_session_descriptor(session_file);
        handle.join().unwrap();
        assert!(response.ok);
        assert_eq!(response.id, "req-1");
        assert!(response.data.is_some());
    }

    #[test]
    fn forwards_native_cancellation_to_mock_app() {
        let _guard = env_lock();
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let handle = thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            let mut request = Vec::new();
            let mut byte = [0_u8; 1];
            while stream.read(&mut byte).unwrap() == 1 {
                if byte[0] == b'\n' {
                    break;
                }
                request.push(byte[0]);
            }
            let request: serde_json::Value = serde_json::from_slice(&request).unwrap();
            assert_eq!(request["type"], "anahtar.passkey.cancel");
            assert_eq!(request["requestId"], "req-1");
            assert!(request.get("params").is_none());
            let response = AppResponse {
                id: request["id"].as_str().unwrap().to_string(),
                ok: true,
                data: None,
                error: None,
            };
            serde_json::to_writer(&mut stream, &response).unwrap();
            stream.write_all(b"\n").unwrap();
        });

        let session_file = install_test_session_descriptor();
        std::env::set_var("ANAHTAR_PASSKEY_APP_ADDR", addr.to_string());
        let response = handle_message_bytes(&valid_cancel_request_json());
        std::env::remove_var("ANAHTAR_PASSKEY_APP_ADDR");
        clear_test_session_descriptor(session_file);
        handle.join().unwrap();
        assert!(response.ok);
        assert_eq!(response.id, "cancel-1");
    }

    #[test]
    fn forwards_user_cancel_from_mock_app() {
        let _guard = env_lock();
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let handle = thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            let mut request = Vec::new();
            let mut byte = [0_u8; 1];
            while stream.read(&mut byte).unwrap() == 1 {
                if byte[0] == b'\n' {
                    break;
                }
                request.push(byte[0]);
            }
            let request: serde_json::Value = serde_json::from_slice(&request).unwrap();
            assert_eq!(request["sessionToken"], "a".repeat(43));
            let response = AppResponse {
                id: request["id"].as_str().unwrap().to_string(),
                ok: false,
                data: None,
                error: Some(ResponseError {
                    kind: "cancelled".to_string(),
                    message: "Passkey assertion was cancelled.".to_string(),
                }),
            };
            serde_json::to_writer(&mut stream, &response).unwrap();
            stream.write_all(b"\n").unwrap();
        });

        let session_file = install_test_session_descriptor();
        std::env::set_var("ANAHTAR_PASSKEY_APP_ADDR", addr.to_string());
        let response = handle_message_bytes(&valid_request_json());
        std::env::remove_var("ANAHTAR_PASSKEY_APP_ADDR");
        clear_test_session_descriptor(session_file);
        handle.join().unwrap();
        assert!(!response.ok);
        assert_eq!(response.error.unwrap().kind, "cancelled");
    }
}
