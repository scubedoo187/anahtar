use anahtar_app::{AnahtarService, WriteMode};
use anahtar_core::{
    generate_password, AddEntryRequest, EditEntryRequest, EntryDetail, EntrySelector, EntrySummary,
    GroupSummary, PasskeyAssertionRequest, PasskeyCreateRequest, PasskeyMetadata,
    PasswordGeneratorOptions, TotpCode, VaultCredentials, WriteReport,
};
use serde::{de::DeserializeOwned, Deserialize, Serialize};
use std::ffi::{c_char, CStr, CString};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::PathBuf;

#[derive(Debug, Serialize)]
struct FfiResponse<T: Serialize> {
    ok: bool,
    data: Option<T>,
    error: Option<FfiError>,
}

#[derive(Debug, Serialize)]
struct FfiError {
    kind: &'static str,
    message: String,
}

#[derive(Debug, Serialize)]
struct BackendStatus {
    status: &'static str,
    version: &'static str,
    service: &'static str,
}

#[derive(Debug, Deserialize)]
struct VaultRequest {
    path: String,
    password: String,
    key_file: Option<String>,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct CreateVaultRequest {
    path: String,
    password: String,
}

#[derive(Debug, Deserialize)]
struct SearchRequest {
    path: String,
    password: String,
    key_file: Option<String>,
    query: String,
}

#[derive(Debug, Deserialize)]
struct ShowEntryRequest {
    path: String,
    password: String,
    key_file: Option<String>,
    selector_kind: String,
    selector_value: String,
    reveal_password: bool,
}

#[derive(Debug, Deserialize)]
struct TotpRequest {
    path: String,
    password: String,
    key_file: Option<String>,
    selector_kind: String,
    selector_value: String,
}

#[derive(Debug, Deserialize)]
struct AddEntryInput {
    group_path: String,
    title: String,
    username: Option<String>,
    password: Option<String>,
    url: Option<String>,
    notes: Option<String>,
    password_generator_options: Option<PasswordGeneratorOptions>,
}

impl From<AddEntryInput> for AddEntryRequest {
    fn from(value: AddEntryInput) -> Self {
        Self {
            group_path: value.group_path,
            title: value.title,
            username: value.username,
            password: value.password,
            url: value.url,
            notes: value.notes,
            password_generator_options: value.password_generator_options,
        }
    }
}

#[derive(Debug, Deserialize)]
struct EditEntryInput {
    title: Option<String>,
    username: Option<String>,
    password: Option<String>,
    url: Option<String>,
    notes: Option<String>,
    password_generator_options: Option<PasswordGeneratorOptions>,
    #[serde(default)]
    group_path: Option<String>,
}

impl From<EditEntryInput> for EditEntryRequest {
    fn from(value: EditEntryInput) -> Self {
        Self {
            title: value.title,
            username: value.username,
            password: value.password,
            url: value.url,
            notes: value.notes,
            password_generator_options: value.password_generator_options,
            group_path: value.group_path,
        }
    }
}

#[derive(Debug, Deserialize)]
struct AddEntryFfiRequest {
    path: String,
    password: String,
    key_file: Option<String>,
    entry: AddEntryInput,
    backup_dir: Option<String>,
    #[serde(default)]
    no_backup: bool,
}

#[derive(Debug, Deserialize)]
struct EditEntryFfiRequest {
    path: String,
    password: String,
    key_file: Option<String>,
    entry_id: String,
    entry: EditEntryInput,
    backup_dir: Option<String>,
    #[serde(default)]
    no_backup: bool,
}

#[derive(Debug, Deserialize)]
struct EntryIdFfiRequest {
    path: String,
    password: String,
    key_file: Option<String>,
    entry_id: String,
    backup_dir: Option<String>,
    #[serde(default)]
    no_backup: bool,
}

#[derive(Debug, Deserialize)]
struct VaultWriteFfiRequest {
    path: String,
    password: String,
    key_file: Option<String>,
    backup_dir: Option<String>,
    #[serde(default)]
    no_backup: bool,
}

#[derive(Debug, Deserialize)]
struct GroupFfiRequest {
    path: String,
    password: String,
    key_file: Option<String>,
    group_path: String,
    backup_dir: Option<String>,
    #[serde(default)]
    no_backup: bool,
}

#[derive(Debug, Deserialize)]
struct RenameGroupFfiRequest {
    path: String,
    password: String,
    key_file: Option<String>,
    group_path: String,
    new_name: String,
    backup_dir: Option<String>,
    #[serde(default)]
    no_backup: bool,
}

#[derive(Debug, Deserialize)]
struct MoveEntryFfiRequest {
    path: String,
    password: String,
    key_file: Option<String>,
    entry_id: String,
    group_path: String,
    backup_dir: Option<String>,
    #[serde(default)]
    no_backup: bool,
}

#[derive(Debug, Deserialize)]
struct CreatePasskeyInput {
    group_path: String,
    title: String,
    rp_id: String,
    user_name: String,
    user_display_name: Option<String>,
    user_handle: Option<String>,
    credential_id: Option<String>,
    discoverable: bool,
}

impl From<CreatePasskeyInput> for PasskeyCreateRequest {
    fn from(value: CreatePasskeyInput) -> Self {
        Self {
            group_path: value.group_path,
            title: value.title,
            rp_id: value.rp_id,
            user_name: value.user_name,
            user_display_name: value.user_display_name,
            user_handle: value.user_handle,
            credential_id: value.credential_id,
            discoverable: value.discoverable,
        }
    }
}

#[derive(Debug, Deserialize)]
struct PasskeyCreateFfiRequest {
    path: String,
    password: String,
    key_file: Option<String>,
    passkey: CreatePasskeyInput,
    backup_dir: Option<String>,
    #[serde(default)]
    no_backup: bool,
}

#[derive(Debug, Deserialize)]
struct PasskeyAssertionFfiRequest {
    path: String,
    password: String,
    key_file: Option<String>,
    rp_id: String,
    origin: String,
    challenge: String,
    credential_id: Option<String>,
    client_data_json: Option<String>,
    backup_dir: Option<String>,
    #[serde(default)]
    no_backup: bool,
}
#[no_mangle]
pub extern "C" fn anahtar_backend_status_json() -> *mut c_char {
    json_response(BackendStatus {
        status: "ok",
        version: env!("CARGO_PKG_VERSION"),
        service: "anahtar-app",
    })
}

#[no_mangle]
pub extern "C" fn anahtar_generate_password_json(request_json: *const c_char) -> *mut c_char {
    request_response(request_json, |options: PasswordGeneratorOptions| {
        generate_password(options).map_err(|error| ffi_error("generation_failed", error))
    })
}

#[no_mangle]
pub extern "C" fn anahtar_create_vault_json(request_json: *const c_char) -> *mut c_char {
    request_response(request_json, |request: CreateVaultRequest| {
        AnahtarService::create_vault(&request.path, &request.password)
            .map_err(|error| ffi_error("create_failed", error))
    })
}

#[no_mangle]
pub extern "C" fn anahtar_unlock_vault_json(request_json: *const c_char) -> *mut c_char {
    request_response(request_json, |request: VaultRequest| {
        let credentials = credentials(&request.password, request.key_file.as_deref());
        AnahtarService::list(&request.path, &credentials)
            .map_err(|error| ffi_error("unlock_failed", error))
    })
}

#[no_mangle]
pub extern "C" fn anahtar_unlock_snapshot_json(request_json: *const c_char) -> *mut c_char {
    request_response(request_json, |request: VaultRequest| {
        let credentials = credentials(&request.password, request.key_file.as_deref());
        AnahtarService::unlock_snapshot(&request.path, &credentials)
            .map_err(|error| ffi_error("unlock_failed", error))
    })
}

#[no_mangle]
pub extern "C" fn anahtar_search_entries_json(request_json: *const c_char) -> *mut c_char {
    request_response(request_json, |request: SearchRequest| {
        let credentials = credentials(&request.password, request.key_file.as_deref());
        AnahtarService::search(&request.path, &credentials, &request.query)
            .map_err(|error| ffi_error("read_failed", error))
    })
}

#[no_mangle]
pub extern "C" fn anahtar_show_entry_json(request_json: *const c_char) -> *mut c_char {
    request_response(request_json, |request: ShowEntryRequest| {
        let credentials = credentials(&request.password, request.key_file.as_deref());
        let selector = entry_selector(&request.selector_kind, request.selector_value);
        AnahtarService::show(
            &request.path,
            &credentials,
            &selector,
            request.reveal_password,
        )
        .map_err(|error| ffi_error("read_failed", error))
    })
}

#[no_mangle]
pub extern "C" fn anahtar_list_passkeys_json(request_json: *const c_char) -> *mut c_char {
    request_response(request_json, |request: VaultRequest| {
        let credentials = credentials(&request.password, request.key_file.as_deref());
        AnahtarService::list_passkeys(&request.path, &credentials)
            .map_err(|error| ffi_error("read_failed", error))
    })
}

#[no_mangle]
pub extern "C" fn anahtar_assert_passkey_json(request_json: *const c_char) -> *mut c_char {
    request_response(request_json, |request: PasskeyAssertionFfiRequest| {
        let credentials = credentials(&request.password, request.key_file.as_deref());
        AnahtarService::assert_passkey_persisted(
            &request.path,
            &credentials,
            PasskeyAssertionRequest {
                rp_id: request.rp_id,
                origin: request.origin,
                challenge: request.challenge,
                credential_id: request.credential_id,
                client_data_json: request.client_data_json,
            },
            write_mode(request.backup_dir, request.no_backup),
        )
        .and_then(required_response)
        .map_err(|error| ffi_error("assertion_failed", error))
    })
}

#[no_mangle]
pub extern "C" fn anahtar_totp_code_json(request_json: *const c_char) -> *mut c_char {
    request_response(request_json, |request: TotpRequest| {
        let credentials = credentials(&request.password, request.key_file.as_deref());
        let selector = entry_selector(&request.selector_kind, request.selector_value);
        AnahtarService::totp(&request.path, &credentials, &selector)
            .map_err(|error| ffi_error("totp_failed", error))
    })
}

#[no_mangle]
pub extern "C" fn anahtar_audit_vault_json(request_json: *const c_char) -> *mut c_char {
    request_response(request_json, |request: VaultRequest| {
        let credentials = credentials(&request.password, request.key_file.as_deref());
        AnahtarService::audit(&request.path, &credentials)
            .map_err(|error| ffi_error("audit_failed", error))
    })
}

#[no_mangle]
pub extern "C" fn anahtar_add_entry_json(request_json: *const c_char) -> *mut c_char {
    request_response(request_json, |request: AddEntryFfiRequest| {
        let credentials = credentials(&request.password, request.key_file.as_deref());
        AnahtarService::add_entry(
            &request.path,
            &credentials,
            request.entry.into(),
            write_mode(request.backup_dir, request.no_backup),
        )
        .and_then(required_report)
        .map_err(|error| ffi_error("write_failed", error))
    })
}

#[no_mangle]
pub extern "C" fn anahtar_create_passkey_json(request_json: *const c_char) -> *mut c_char {
    request_response(request_json, |request: PasskeyCreateFfiRequest| {
        let credentials = credentials(&request.password, request.key_file.as_deref());
        AnahtarService::create_passkey(
            &request.path,
            &credentials,
            request.passkey.into(),
            write_mode(request.backup_dir, request.no_backup),
        )
        .and_then(required_report)
        .map_err(|error| ffi_error("write_failed", error))
    })
}

#[no_mangle]
pub extern "C" fn anahtar_edit_entry_json(request_json: *const c_char) -> *mut c_char {
    request_response(request_json, |request: EditEntryFfiRequest| {
        let credentials = credentials(&request.password, request.key_file.as_deref());
        AnahtarService::edit_entry(
            &request.path,
            &credentials,
            &request.entry_id,
            request.entry.into(),
            write_mode(request.backup_dir, request.no_backup),
        )
        .and_then(required_report)
        .map_err(|error| ffi_error("write_failed", error))
    })
}

#[no_mangle]
pub extern "C" fn anahtar_delete_entry_json(request_json: *const c_char) -> *mut c_char {
    request_response(request_json, |request: EntryIdFfiRequest| {
        let credentials = credentials(&request.password, request.key_file.as_deref());
        AnahtarService::delete_entry(
            &request.path,
            &credentials,
            &request.entry_id,
            write_mode(request.backup_dir, request.no_backup),
        )
        .and_then(required_report)
        .map_err(|error| ffi_error("write_failed", error))
    })
}

#[no_mangle]
pub extern "C" fn anahtar_trash_entry_json(request_json: *const c_char) -> *mut c_char {
    request_response(request_json, |request: EntryIdFfiRequest| {
        let credentials = credentials(&request.password, request.key_file.as_deref());
        AnahtarService::trash_entry(
            &request.path,
            &credentials,
            &request.entry_id,
            write_mode(request.backup_dir, request.no_backup),
        )
        .and_then(required_report)
        .map_err(|error| ffi_error("write_failed", error))
    })
}

#[no_mangle]
pub extern "C" fn anahtar_empty_recycle_bin_json(request_json: *const c_char) -> *mut c_char {
    request_response(request_json, |request: VaultWriteFfiRequest| {
        let credentials = credentials(&request.password, request.key_file.as_deref());
        AnahtarService::empty_recycle_bin(
            &request.path,
            &credentials,
            write_mode(request.backup_dir, request.no_backup),
        )
        .and_then(required_report)
        .map_err(|error| ffi_error("write_failed", error))
    })
}

#[no_mangle]
pub extern "C" fn anahtar_add_group_json(request_json: *const c_char) -> *mut c_char {
    request_response(request_json, |request: GroupFfiRequest| {
        let credentials = credentials(&request.password, request.key_file.as_deref());
        AnahtarService::add_group(
            &request.path,
            &credentials,
            &request.group_path,
            write_mode(request.backup_dir, request.no_backup),
        )
        .and_then(required_report)
        .map_err(|error| ffi_error("write_failed", error))
    })
}

#[no_mangle]
pub extern "C" fn anahtar_rename_group_json(request_json: *const c_char) -> *mut c_char {
    request_response(request_json, |request: RenameGroupFfiRequest| {
        let credentials = credentials(&request.password, request.key_file.as_deref());
        AnahtarService::rename_group(
            &request.path,
            &credentials,
            &request.group_path,
            &request.new_name,
            write_mode(request.backup_dir, request.no_backup),
        )
        .and_then(required_report)
        .map_err(|error| ffi_error("write_failed", error))
    })
}

#[no_mangle]
pub extern "C" fn anahtar_delete_group_json(request_json: *const c_char) -> *mut c_char {
    request_response(request_json, |request: GroupFfiRequest| {
        let credentials = credentials(&request.password, request.key_file.as_deref());
        let entries = AnahtarService::list(&request.path, &credentials)
            .map_err(|error| ffi_error("write_failed", error))?;
        let entry_count = entries
            .iter()
            .filter(|entry| entry_is_in_group(&entry.group_path, &request.group_path))
            .count();
        if entry_count > 0 {
            return Err(FfiError {
                kind: "write_failed",
                message: format!("group contains {entry_count} entries"),
            });
        }
        AnahtarService::delete_group(
            &request.path,
            &credentials,
            &request.group_path,
            write_mode(request.backup_dir, request.no_backup),
        )
        .and_then(required_report)
        .map_err(|error| ffi_error("write_failed", error))
    })
}

#[no_mangle]
pub extern "C" fn anahtar_move_entry_json(request_json: *const c_char) -> *mut c_char {
    request_response(request_json, |request: MoveEntryFfiRequest| {
        let credentials = credentials(&request.password, request.key_file.as_deref());
        AnahtarService::move_entry(
            &request.path,
            &credentials,
            &EntrySelector::Id(request.entry_id),
            &request.group_path,
            write_mode(request.backup_dir, request.no_backup),
        )
        .and_then(required_report)
        .map_err(|error| ffi_error("write_failed", error))
    })
}

#[no_mangle]
pub extern "C" fn anahtar_list_groups_json(request_json: *const c_char) -> *mut c_char {
    request_response(request_json, |request: VaultRequest| {
        let credentials = credentials(&request.password, request.key_file.as_deref());
        AnahtarService::groups(&request.path, &credentials)
            .map_err(|error| ffi_error("group_failed", error))
    })
}

/// Frees a string allocated by Anahtar FFI functions.
///
/// # Safety
///
/// `ptr` must be either null or a pointer returned by an Anahtar FFI function
/// that transfers ownership to the caller. It must not be freed more than once.
#[no_mangle]
pub unsafe extern "C" fn anahtar_string_free(ptr: *mut c_char) {
    if ptr.is_null() {
        return;
    }
    unsafe {
        drop(CString::from_raw(ptr));
    }
}

fn request_response<Request, Response, F>(request_json: *const c_char, handler: F) -> *mut c_char
where
    Request: DeserializeOwned,
    Response: Serialize,
    F: FnOnce(Request) -> Result<Response, FfiError>,
{
    let result = catch_unwind(AssertUnwindSafe(|| -> Result<Response, FfiError> {
        let request = parse_request::<Request>(request_json)?;
        handler(request)
    }));

    match result {
        Ok(Ok(data)) => json_response(data),
        Ok(Err(error)) => json_error(error),
        Err(_) => json_error(FfiError {
            kind: "panic",
            message: "The Rust backend stopped unexpectedly.".to_string(),
        }),
    }
}

fn parse_request<T: DeserializeOwned>(request_json: *const c_char) -> Result<T, FfiError> {
    if request_json.is_null() {
        return Err(FfiError {
            kind: "validation_failed",
            message: "request is required".to_string(),
        });
    }
    let json = unsafe { CStr::from_ptr(request_json) }
        .to_str()
        .map_err(|_| FfiError {
            kind: "validation_failed",
            message: "request must be valid UTF-8".to_string(),
        })?;
    serde_json::from_str(json).map_err(|error| FfiError {
        kind: "validation_failed",
        message: error.to_string(),
    })
}

fn credentials(password: &str, key_file: Option<&str>) -> VaultCredentials {
    match key_file.filter(|value| !value.trim().is_empty()) {
        Some(key_file) => VaultCredentials::with_key_file(password.to_string(), key_file),
        None => VaultCredentials::password_only(password.to_string()),
    }
}

fn write_mode(backup_dir: Option<String>, no_backup: bool) -> WriteMode {
    if no_backup {
        return WriteMode::InPlaceNoBackup;
    }
    WriteMode::InPlace {
        backup_dir: backup_dir
            .filter(|value| !value.trim().is_empty())
            .map(PathBuf::from),
    }
}

fn required_report(report: Option<WriteReport>) -> anahtar_core::Result<WriteReport> {
    report.ok_or_else(|| {
        anahtar_core::AnahtarError::VerificationFailed("write returned no report".to_string())
    })
}

fn required_response<T>(response: Option<T>) -> anahtar_core::Result<T> {
    response.ok_or_else(|| {
        anahtar_core::AnahtarError::VerificationFailed("operation returned no response".to_string())
    })
}

fn entry_is_in_group(entry_group_path: &str, group_path: &str) -> bool {
    let entry = normalize_group_path(entry_group_path);
    let group = normalize_group_path(group_path);
    entry == group || entry.starts_with(&format!("{group}/"))
}

fn normalize_group_path(path: &str) -> String {
    path.trim()
        .trim_matches('/')
        .strip_prefix("Root/")
        .or_else(|| path.trim().trim_matches('/').strip_prefix("root/"))
        .unwrap_or_else(|| path.trim().trim_matches('/'))
        .to_string()
}

fn entry_selector(kind: &str, value: String) -> EntrySelector {
    match kind {
        "id" => EntrySelector::Id(value),
        "title" => EntrySelector::Title(value),
        "url" => EntrySelector::Url(value),
        "username" => EntrySelector::Username(value),
        _ => EntrySelector::Auto(value),
    }
}

fn ffi_error(kind: &'static str, error: impl std::fmt::Display) -> FfiError {
    FfiError {
        kind,
        message: error.to_string(),
    }
}

fn json_response<T: Serialize>(data: T) -> *mut c_char {
    let response = FfiResponse {
        ok: true,
        data: Some(data),
        error: None,
    };
    json_to_c_string(&response)
}

fn json_error(error: FfiError) -> *mut c_char {
    let response: FfiResponse<()> = FfiResponse {
        ok: false,
        data: None,
        error: Some(error),
    };
    json_to_c_string(&response)
}

fn json_to_c_string<T: Serialize>(value: &T) -> *mut c_char {
    match serde_json::to_string(value) {
        Ok(json) => CString::new(json)
            .unwrap_or_else(|_| {
                CString::new(internal_error_json("nul byte in json response")).unwrap()
            })
            .into_raw(),
        Err(error) => CString::new(internal_error_json(&error.to_string()))
            .expect("static error json must not contain nul")
            .into_raw(),
    }
}

fn internal_error_json(message: &str) -> String {
    let escaped = message.replace('"', "\\\"");
    format!(
        r#"{{"ok":false,"data":null,"error":{{"kind":"serialization_failed","message":"{escaped}"}}}}"#
    )
}

#[allow(dead_code)]
fn _assert_dtos_are_serializable(
    _: EntrySummary,
    _: EntryDetail,
    _: GroupSummary,
    _: TotpCode,
    _: PasskeyMetadata,
) {
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::CStr;

    #[test]
    fn backend_status_returns_json() {
        let ptr = anahtar_backend_status_json();
        assert!(!ptr.is_null());
        let json = unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string();
        unsafe { anahtar_string_free(ptr) };

        let value: serde_json::Value = serde_json::from_str(&json).unwrap();
        assert_eq!(value["ok"], true);
        assert_eq!(value["data"]["status"], "ok");
        assert_eq!(value["data"]["service"], "anahtar-app");
    }

    #[test]
    fn generates_password_without_exposing_it_in_errors() {
        let request = CString::new(
            r#"{"length":24,"include_digits":false,"include_symbols":false,"exclude_ambiguous":true}"#,
        )
        .unwrap();
        let ptr = anahtar_generate_password_json(request.as_ptr());
        let json = unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string();
        unsafe { anahtar_string_free(ptr) };
        let value: serde_json::Value = serde_json::from_str(&json).unwrap();
        assert_eq!(value["ok"], true);
        let password = value["data"]["password"].as_str().unwrap();
        assert_eq!(password.len(), 24);
        assert!(password.bytes().all(|byte| byte.is_ascii_alphabetic()));
        assert!(password.bytes().all(|byte| !b"Il1Oo0".contains(&byte)));

        let invalid = CString::new(
            r#"{"length":7,"include_digits":true,"include_symbols":true,"exclude_ambiguous":false}"#,
        )
        .unwrap();
        let invalid_ptr = anahtar_generate_password_json(invalid.as_ptr());
        let invalid_json = unsafe { CStr::from_ptr(invalid_ptr) }
            .to_string_lossy()
            .to_string();
        unsafe { anahtar_string_free(invalid_ptr) };
        let invalid_value: serde_json::Value = serde_json::from_str(&invalid_json).unwrap();
        assert_eq!(invalid_value["ok"], false);
        assert_eq!(invalid_value["error"]["kind"], "generation_failed");
        assert!(!invalid_json.contains("\"data\":{\"password\""));
    }

    #[test]
    fn create_vault_returns_safe_initial_snapshot() {
        let directory = tempfile::tempdir().unwrap();
        let output = directory.path().join("ffi-new-vault.kdbx");
        let request = CString::new(format!(
            r#"{{"path":"{}","password":"ffi-create-password"}}"#,
            output.display()
        ))
        .unwrap();
        let ptr = anahtar_create_vault_json(request.as_ptr());
        let json = unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string();
        unsafe { anahtar_string_free(ptr) };
        let value: serde_json::Value = serde_json::from_str(&json).unwrap();
        assert_eq!(value["ok"], true);
        assert!(value["data"]["entries"].as_array().unwrap().is_empty());
        assert!(value["data"]["passkeys"].as_array().unwrap().is_empty());
        assert!(value["data"]["groups"].as_array().unwrap().len() >= 3);
        assert!(!json.contains("ffi-create-password"));
    }

    #[test]
    fn entry_rule_round_trips_without_becoming_a_custom_field() {
        let dir = tempfile::tempdir().unwrap();
        let source = dir.path().join("rule-source.kdbx");
        std::fs::copy(test_vault_path(), &source).unwrap();
        let add_request = CString::new(format!(
            r#"{{"path":"{}","password":"testpass","key_file":null,"entry":{{"group_path":"General/Web","title":"FFI Rule","username":null,"password":"ffi-rule-password","url":null,"notes":null,"password_generator_options":{{"length":24,"include_digits":false,"include_symbols":true,"exclude_ambiguous":true}}}},"backup_dir":null,"no_backup":true}}"#,
            source.display()
        ))
        .unwrap();
        let add_ptr = anahtar_add_entry_json(add_request.as_ptr());
        let add_json = unsafe { CStr::from_ptr(add_ptr) }
            .to_string_lossy()
            .to_string();
        unsafe { anahtar_string_free(add_ptr) };
        let add_value: serde_json::Value = serde_json::from_str(&add_json).unwrap();
        assert_eq!(add_value["ok"], true);
        let id = add_value["data"]["changed_entry_id"].as_str().unwrap();

        let show_request = CString::new(format!(
            r#"{{"path":"{}","password":"testpass","key_file":null,"selector_kind":"id","selector_value":"{}","reveal_password":false}}"#,
            source.display(), id
        ))
        .unwrap();
        let show_ptr = anahtar_show_entry_json(show_request.as_ptr());
        let show_json = unsafe { CStr::from_ptr(show_ptr) }
            .to_string_lossy()
            .to_string();
        unsafe { anahtar_string_free(show_ptr) };
        let show_value: serde_json::Value = serde_json::from_str(&show_json).unwrap();
        assert_eq!(show_value["ok"], true);
        assert_eq!(
            show_value["data"]["password_generator_options"]["length"],
            24
        );
        assert!(show_value["data"]["custom_fields"]
            .as_array()
            .unwrap()
            .iter()
            .all(|field| field["key"] != "Anahtar.PasswordGenerator.Rule"));
        assert!(!show_json.contains("ffi-rule-password"));
    }

    #[test]
    fn unlock_vault_returns_entries() {
        let vault = test_vault_path();
        let request = CString::new(format!(
            r#"{{"path":"{}","password":"testpass","key_file":null}}"#,
            vault.display()
        ))
        .unwrap();
        let ptr = anahtar_unlock_vault_json(request.as_ptr());
        let json = unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string();
        unsafe { anahtar_string_free(ptr) };

        let value: serde_json::Value = serde_json::from_str(&json).unwrap();
        assert_eq!(value["ok"], true);
        assert!(value["data"].as_array().unwrap().len() >= 4);
    }

    #[test]
    fn unlock_snapshot_returns_entries_groups_and_passkeys_without_credentials() {
        let vault = test_vault_path();
        let request = CString::new(format!(
            r#"{{"path":"{}","password":"testpass","key_file":null}}"#,
            vault.display()
        ))
        .unwrap();
        let ptr = anahtar_unlock_snapshot_json(request.as_ptr());
        let json = unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string();
        unsafe { anahtar_string_free(ptr) };

        let value: serde_json::Value = serde_json::from_str(&json).unwrap();
        assert_eq!(value["ok"], true);
        assert!(value["data"]["entries"].as_array().unwrap().len() >= 4);
        assert!(!value["data"]["groups"].as_array().unwrap().is_empty());
        assert!(value["data"]["passkeys"].as_array().unwrap().is_empty());
        let details = value["data"]["details"].as_array().unwrap();
        assert_eq!(
            details.len(),
            value["data"]["entries"].as_array().unwrap().len()
        );
        assert!(details
            .iter()
            .all(|detail| detail.get("password").is_none()));
        assert!(!json.contains("testpass"));
    }

    #[test]
    fn edit_with_group_path_moves_entry_in_one_write() {
        let dir = tempfile::tempdir().unwrap();
        let source = dir.path().join("edit-move.kdbx");
        std::fs::copy(test_vault_path(), &source).unwrap();
        let path = source.display();
        let snapshot = call(
            anahtar_unlock_snapshot_json,
            format!(r#"{{"path":"{path}","password":"testpass","key_file":null}}"#),
        );
        let entry = &snapshot["data"]["entries"][0];
        let id = entry["id"].as_str().unwrap();
        let target = snapshot["data"]["groups"]
            .as_array()
            .unwrap()
            .iter()
            .map(|group| group["path"].as_str().unwrap())
            // Root has no parent separator and is not a valid move target.
            .filter(|group| group.contains('/'))
            .map(normalize_group_path)
            .find(|group| *group != normalize_group_path(entry["group_path"].as_str().unwrap()))
            .unwrap();

        let edited = call(
            anahtar_edit_entry_json,
            format!(
                r#"{{"path":"{path}","password":"testpass","key_file":null,"entry_id":"{id}","entry":{{"title":"Moved Title","username":null,"password":null,"url":null,"notes":null,"password_generator_options":null,"group_path":"{target}"}},"backup_dir":null,"no_backup":true}}"#
            ),
        );
        assert_eq!(edited["ok"], true, "{edited}");

        let after = call(
            anahtar_unlock_snapshot_json,
            format!(r#"{{"path":"{path}","password":"testpass","key_file":null}}"#),
        );
        let moved = after["data"]["entries"]
            .as_array()
            .unwrap()
            .iter()
            .find(|candidate| candidate["id"] == id)
            .unwrap();
        assert_eq!(moved["title"], "Moved Title");
        assert_eq!(
            normalize_group_path(moved["group_path"].as_str().unwrap()),
            target
        );
    }

    #[test]
    fn trash_uses_kdbx_recycle_bin_and_reuses_it() {
        let dir = tempfile::tempdir().unwrap();
        let source = dir.path().join("trash.kdbx");
        std::fs::copy(test_vault_path(), &source).unwrap();
        let path = source.display();
        let unlock = format!(r#"{{"path":"{path}","password":"testpass","key_file":null}}"#);
        let before = call(anahtar_unlock_snapshot_json, unlock.clone());
        assert!(before["data"]["recycle_bin_group_id"].is_null());
        let group_count = before["data"]["groups"].as_array().unwrap().len();

        for index in 0..2 {
            let id = before["data"]["entries"][index]["id"].as_str().unwrap();
            let trashed = call(
                anahtar_trash_entry_json,
                format!(
                    r#"{{"path":"{path}","password":"testpass","key_file":null,"entry_id":"{id}","backup_dir":null,"no_backup":true}}"#
                ),
            );
            assert_eq!(trashed["ok"], true, "{trashed}");
        }

        let after = call(anahtar_unlock_snapshot_json, unlock);
        let bin_id = after["data"]["recycle_bin_group_id"].as_str().unwrap();
        let groups = after["data"]["groups"].as_array().unwrap();
        assert_eq!(groups.len(), group_count + 1, "second trash reuses the bin");
        let bin = groups.iter().find(|group| group["id"] == bin_id).unwrap();
        assert_eq!(bin["name"], "Recycle Bin");
        assert_eq!(bin["entry_count"], 2);
    }

    #[test]
    fn empty_recycle_bin_deletes_only_bin_contents() {
        let dir = tempfile::tempdir().unwrap();
        let source = dir.path().join("empty-bin.kdbx");
        std::fs::copy(test_vault_path(), &source).unwrap();
        let path = source.display();
        let unlock = format!(r#"{{"path":"{path}","password":"testpass","key_file":null}}"#);
        let write = format!(
            r#"{{"path":"{path}","password":"testpass","key_file":null,"backup_dir":null,"no_backup":true}}"#
        );

        let no_bin = call(anahtar_empty_recycle_bin_json, write.clone());
        assert_eq!(no_bin["ok"], false, "{no_bin}");

        let before = call(anahtar_unlock_snapshot_json, unlock.clone());
        let entries = before["data"]["entries"].as_array().unwrap();
        let trashed_id = entries[0]["id"].as_str().unwrap();
        let kept_id = entries[1]["id"].as_str().unwrap();
        let trashed = call(
            anahtar_trash_entry_json,
            format!(
                r#"{{"path":"{path}","password":"testpass","key_file":null,"entry_id":"{trashed_id}","backup_dir":null,"no_backup":true}}"#
            ),
        );
        assert_eq!(trashed["ok"], true, "{trashed}");

        let emptied = call(anahtar_empty_recycle_bin_json, write.clone());
        assert_eq!(emptied["ok"], true, "{emptied}");
        assert_eq!(emptied["data"]["operation"], "empty_recycle_bin");
        assert_eq!(
            emptied["data"]["output_entry_count"].as_u64().unwrap() + 1,
            emptied["data"]["input_entry_count"].as_u64().unwrap()
        );

        let after = call(anahtar_unlock_snapshot_json, unlock);
        let ids: Vec<&str> = after["data"]["entries"]
            .as_array()
            .unwrap()
            .iter()
            .map(|entry| entry["id"].as_str().unwrap())
            .collect();
        assert!(!ids.contains(&trashed_id));
        assert!(ids.contains(&kept_id));
        assert!(
            after["data"]["recycle_bin_group_id"].is_string(),
            "bin is kept"
        );

        let again = call(anahtar_empty_recycle_bin_json, write);
        assert_eq!(again["ok"], false, "empty bin is an error, not a write");
    }

    fn call(
        function: extern "C" fn(*const c_char) -> *mut c_char,
        request: String,
    ) -> serde_json::Value {
        let request = CString::new(request).unwrap();
        let ptr = function(request.as_ptr());
        let json = unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string();
        unsafe { anahtar_string_free(ptr) };
        serde_json::from_str(&json).unwrap()
    }

    #[test]
    fn wrong_password_returns_safe_error() {
        let vault = test_vault_path();
        let request = CString::new(format!(
            r#"{{"path":"{}","password":"wrong","key_file":null}}"#,
            vault.display()
        ))
        .unwrap();
        let ptr = anahtar_unlock_vault_json(request.as_ptr());
        let json = unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string();
        unsafe { anahtar_string_free(ptr) };

        let value: serde_json::Value = serde_json::from_str(&json).unwrap();
        assert_eq!(value["ok"], false);
        assert_eq!(value["error"]["kind"], "unlock_failed");
        assert!(!json.contains("wrong"));
    }

    #[test]
    fn passkey_endpoints_support_create_list_and_assert() {
        let dir = tempfile::tempdir().unwrap();
        let source = dir.path().join("source.kdbx");
        std::fs::copy(test_vault_path(), &source).unwrap();

        let ffi_credential_id = "ZmZpLWNyZWRlbnRpYWw";
        let create_request = CString::new(format!(
            r#"{{"path":"{}","password":"testpass","key_file":null,"passkey":{{"group_path":"General/Web","title":"FFI Passkey","rp_id":"github.com","user_name":"ffi-user","user_display_name":"FFI User","user_handle":null,"credential_id":"{}","discoverable":true}},"backup_dir":null,"no_backup":true}}"#,
            source.display(), ffi_credential_id
        ))
        .unwrap();
        let create_ptr = anahtar_create_passkey_json(create_request.as_ptr());
        let create_json = unsafe { CStr::from_ptr(create_ptr) }
            .to_string_lossy()
            .to_string();
        unsafe { anahtar_string_free(create_ptr) };
        let create_value: serde_json::Value = serde_json::from_str(&create_json).unwrap();
        assert_eq!(create_value["ok"], true);
        let entry_id = create_value["data"]["changed_entry_id"]
            .as_str()
            .expect("created entry id")
            .to_string();

        let show_request = CString::new(format!(
            r#"{{"path":"{}","password":"testpass","key_file":null,"selector_kind":"id","selector_value":"{}","reveal_password":true}}"#,
            source.display(), entry_id
        ))
        .unwrap();
        let show_ptr = anahtar_show_entry_json(show_request.as_ptr());
        let show_json = unsafe { CStr::from_ptr(show_ptr) }
            .to_string_lossy()
            .to_string();
        unsafe { anahtar_string_free(show_ptr) };
        let show_value: serde_json::Value = serde_json::from_str(&show_json).unwrap();
        assert_eq!(show_value["ok"], true);
        assert!(!show_json.contains("Anahtar.Passkey.PrivateKey"));

        let list_request = CString::new(format!(
            r#"{{"path":"{}","password":"testpass","key_file":null}}"#,
            source.display()
        ))
        .unwrap();
        let list_ptr = anahtar_list_passkeys_json(list_request.as_ptr());
        let list_json = unsafe { CStr::from_ptr(list_ptr) }
            .to_string_lossy()
            .to_string();
        unsafe { anahtar_string_free(list_ptr) };
        let list_value: serde_json::Value = serde_json::from_str(&list_json).unwrap();
        assert_eq!(list_value["ok"], true);
        let passkeys = list_value["data"].as_array().unwrap();
        assert!(passkeys
            .iter()
            .any(|entry| entry["title"].as_str() == Some("FFI Passkey")));

        let assert_request = CString::new(format!(
            r#"{{"path":"{}","password":"testpass","key_file":null,"rp_id":"github.com","origin":"https://github.com","challenge":"ffi-challenge","credential_id":"{}","client_data_json":null,"backup_dir":null,"no_backup":true}}"#,
            source.display(), ffi_credential_id
        ))
        .unwrap();
        let assert_ptr = anahtar_assert_passkey_json(assert_request.as_ptr());
        let assert_json = unsafe { CStr::from_ptr(assert_ptr) }
            .to_string_lossy()
            .to_string();
        unsafe { anahtar_string_free(assert_ptr) };
        let assert_value: serde_json::Value = serde_json::from_str(&assert_json).unwrap();
        assert_eq!(assert_value["ok"], true);
        assert!(assert_value["data"]["signature"].as_str().is_some());
        assert_eq!(assert_value["data"]["signature_counter"], 1);

        let list_after_ptr = anahtar_list_passkeys_json(list_request.as_ptr());
        let list_after_json = unsafe { CStr::from_ptr(list_after_ptr) }
            .to_string_lossy()
            .to_string();
        unsafe { anahtar_string_free(list_after_ptr) };
        let list_after_value: serde_json::Value = serde_json::from_str(&list_after_json).unwrap();
        let counter = list_after_value["data"]
            .as_array()
            .unwrap()
            .iter()
            .find(|entry| entry["title"].as_str() == Some("FFI Passkey"))
            .unwrap()["signature_counter"]
            .as_u64()
            .unwrap();
        assert_eq!(counter, 1);
    }

    #[test]
    fn delete_group_rejects_descendant_entries() {
        let vault = test_vault_path();
        let request = CString::new(format!(
            r#"{{"path":"{}","password":"testpass","key_file":null,"group_path":"General","backup_dir":null}}"#,
            vault.display()
        ))
        .unwrap();
        let ptr = anahtar_delete_group_json(request.as_ptr());
        let json = unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string();
        unsafe { anahtar_string_free(ptr) };

        let value: serde_json::Value = serde_json::from_str(&json).unwrap();
        assert_eq!(value["ok"], false);
        assert_eq!(value["error"]["kind"], "write_failed");
        assert!(value["error"]["message"]
            .as_str()
            .unwrap()
            .contains("group contains"));
    }

    fn test_vault_path() -> std::path::PathBuf {
        std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../..")
            .join("test-vaults/generated/phase3-base.kdbx")
    }
}
