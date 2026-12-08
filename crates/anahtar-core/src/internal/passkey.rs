//! Passkey signing, relying-party/origin checks, key generation and stored-metadata validation.

use super::*;

pub(super) fn sign_passkey_assertion(
    db: &Database,
    request: PasskeyAssertionRequest,
) -> Result<(String, PasskeyAssertionResponse)> {
    let (entry_id, metadata) = find_passkey_entry_for_assertion(db, &request)?;
    if metadata.rp_id != request.rp_id {
        return Err(AnahtarError::VerificationFailed(
            "request rp_id does not match stored passkey rp_id".to_string(),
        ));
    }
    if !passkey_origin_matches_rp_id(&request.origin, &metadata.rp_id) {
        return Err(AnahtarError::VerificationFailed(
            "request origin does not match stored rp_id".to_string(),
        ));
    }

    let entry = find_entry(db, &entry_id)
        .ok_or_else(|| AnahtarError::VerificationFailed("passkey entry missing".to_string()))?;
    ensure_passkey_private_key_protected(&entry)?;
    let private_key_bytes = passkey_private_key_bytes(&entry)?;
    if private_key_bytes.len() != 32 {
        return Err(AnahtarError::VerificationFailed(
            "invalid passkey private key encoding".to_string(),
        ));
    }
    let mut private_key_array = [0_u8; 32];
    private_key_array.copy_from_slice(&private_key_bytes);
    let signing_key = SigningKey::from_bytes(&private_key_array.into())
        .map_err(|_| AnahtarError::VerificationFailed("invalid passkey private key".to_string()))?;

    let rp_hash = Sha256::digest(metadata.rp_id.as_bytes());
    let signature_counter = metadata.signature_counter.checked_add(1).ok_or_else(|| {
        AnahtarError::VerificationFailed("passkey signature counter overflow".to_string())
    })?;
    let mut authenticator_data = Vec::with_capacity(37);
    authenticator_data.extend_from_slice(&rp_hash);
    authenticator_data.push(0x01);
    authenticator_data.extend_from_slice(&signature_counter.to_be_bytes());

    let client_data_json = client_data_json_for_assertion(&request)?;
    let client_data_hash = Sha256::digest(client_data_json.as_bytes());
    let mut to_sign = authenticator_data.clone();
    to_sign.extend_from_slice(&client_data_hash);

    let signature: p256::ecdsa::Signature = signing_key.sign(&to_sign);

    Ok((
        entry_id,
        PasskeyAssertionResponse {
            credential_id: metadata.credential_id,
            authenticator_data: URL_SAFE_NO_PAD.encode(authenticator_data),
            client_data_json,
            signature: URL_SAFE_NO_PAD.encode(signature.to_der().to_bytes()),
            user_handle: Some(metadata.user_handle),
            signature_counter,
        },
    ))
}

pub(super) fn assert_passkey_and_increment_counter(
    db: &mut Database,
    request: PasskeyAssertionRequest,
) -> Result<(String, PasskeyAssertionResponse)> {
    let (entry_id, response) = sign_passkey_assertion(db, request)?;
    let uuid = Uuid::parse_str(&entry_id)
        .map_err(|_| AnahtarError::VerificationFailed("invalid passkey entry id".to_string()))?;
    let mut entry = db
        .entry_mut(keepass::db::EntryId::from_uuid(uuid))
        .ok_or_else(|| AnahtarError::VerificationFailed("passkey entry missing".to_string()))?;
    entry.set_unprotected(
        PASSKEY_SIGNATURE_COUNTER_FIELD,
        response.signature_counter.to_string(),
    );
    Ok((entry_id, response))
}

pub(super) fn find_passkey_entry_for_assertion(
    db: &Database,
    request: &PasskeyAssertionRequest,
) -> Result<(String, PasskeyMetadata)> {
    let mut matches = list_passkeys(db)
        .into_iter()
        .filter(|metadata| metadata.supported)
        .filter(|metadata| metadata.rp_id == request.rp_id)
        .collect::<Vec<_>>();

    if let Some(credential_id) = request.credential_id.as_ref() {
        matches.retain(|metadata| metadata.credential_id == *credential_id);
    }

    let chosen = match matches.len() {
        0 => {
            return Err(AnahtarError::VerificationFailed(
                "no matching passkey credential for assertion request".to_string(),
            ))
        }
        1 => matches.remove(0),
        _ => {
            return Err(AnahtarError::VerificationFailed(
                "multiple matching passkey credentials; credential_id is required".to_string(),
            ))
        }
    };

    let entry_id = chosen.entry_id.clone();
    Ok((entry_id, chosen))
}

pub(super) fn passkey_private_key_bytes(entry: &EntryRef<'_>) -> Result<Vec<u8>> {
    let raw = passkey_field(entry, PASSKEY_PRIVATE_KEY_FIELD).ok_or_else(|| {
        AnahtarError::VerificationFailed("passkey private key missing".to_string())
    })?;
    URL_SAFE_NO_PAD.decode(raw).map_err(|_| {
        AnahtarError::VerificationFailed("invalid passkey private key encoding".to_string())
    })
}

pub(super) fn ensure_passkey_private_key_protected(entry: &EntryRef<'_>) -> Result<()> {
    match entry.fields.get(PASSKEY_PRIVATE_KEY_FIELD) {
        Some(value) if value.is_protected() => Ok(()),
        Some(_) => Err(AnahtarError::VerificationFailed(
            "passkey private key field is not protected".to_string(),
        )),
        None => Err(AnahtarError::VerificationFailed(
            "passkey private key missing".to_string(),
        )),
    }
}

pub(super) fn client_data_json_for_assertion(request: &PasskeyAssertionRequest) -> Result<String> {
    if let Some(client_data_json) = request.client_data_json.as_ref() {
        let value: serde_json::Value = serde_json::from_str(client_data_json)
            .map_err(|_| AnahtarError::VerificationFailed("invalid clientDataJSON".to_string()))?;
        if value.get("type").and_then(|value| value.as_str()) != Some("webauthn.get") {
            return Err(AnahtarError::VerificationFailed(
                "clientDataJSON type mismatch".to_string(),
            ));
        }
        if value.get("origin").and_then(|value| value.as_str()) != Some(request.origin.as_str()) {
            return Err(AnahtarError::VerificationFailed(
                "clientDataJSON origin mismatch".to_string(),
            ));
        }
        if value.get("challenge").and_then(|value| value.as_str())
            != Some(request.challenge.as_str())
        {
            return Err(AnahtarError::VerificationFailed(
                "clientDataJSON challenge mismatch".to_string(),
            ));
        }
        return Ok(client_data_json.clone());
    }

    Ok(serde_json::json!({
        "type": "webauthn.get",
        "challenge": request.challenge,
        "origin": request.origin,
    })
    .to_string())
}

pub(super) fn canonicalize_rp_id(value: &str) -> Result<String> {
    let normalized = value.trim().trim_end_matches('.').to_lowercase();

    if normalized.is_empty() {
        return Err(AnahtarError::VerificationFailed(
            "passkey rp_id is required and cannot be empty".to_string(),
        ));
    }
    if normalized.contains("://")
        || normalized.contains('/')
        || normalized.contains('?')
        || normalized.contains('#')
        || normalized.contains(':')
        || normalized.chars().any(char::is_whitespace)
    {
        return Err(AnahtarError::VerificationFailed(
            "passkey rp_id must be a host name without scheme, port, path, query, or fragment"
                .to_string(),
        ));
    }

    Ok(normalized)
}

pub(super) fn passkey_origin_matches_rp_id(origin: &str, rp_id: &str) -> bool {
    let Ok(parsed) = Url::parse(origin.trim()) else {
        return false;
    };
    if parsed.scheme() != "https" {
        return false;
    }
    if !parsed.username().is_empty() || parsed.password().is_some() {
        return false;
    }
    if parsed.path() != "/" || parsed.query().is_some() || parsed.fragment().is_some() {
        return false;
    }
    let Some(host) = parsed.host_str() else {
        return false;
    };
    host.trim_end_matches('.').eq_ignore_ascii_case(rp_id)
}

pub(super) fn generate_p256_keypair_base64() -> (String, String) {
    let mut rng = rand::thread_rng();
    let mut private_key_bytes = [0_u8; 32];
    let signing_key = loop {
        rng.fill_bytes(&mut private_key_bytes);
        if let Ok(key) = SigningKey::from_bytes(&private_key_bytes.into()) {
            break key;
        }
    };
    let private_key = signing_key.to_bytes();
    let public_key = signing_key.verifying_key().to_sec1_point(false);

    (
        URL_SAFE_NO_PAD.encode(private_key),
        URL_SAFE_NO_PAD.encode(public_key.as_bytes()),
    )
}
pub(super) fn random_base64url(len: usize) -> String {
    let mut bytes = vec![0_u8; len];
    let mut rng = rand::thread_rng();
    rng.fill_bytes(&mut bytes);
    URL_SAFE_NO_PAD.encode(bytes)
}

pub(super) fn passkey_metadata_from_entry(
    entry: EntryRef<'_>,
    group_path: String,
) -> Option<PasskeyMetadata> {
    if !entry.fields.contains_key(PASSKEY_SCHEMA_VERSION_FIELD)
        && !entry.fields.contains_key(PASSKEY_RP_ID_FIELD)
        && !entry.fields.contains_key(PASSKEY_CREDENTIAL_ID_FIELD)
    {
        return None;
    }

    let schema_version = passkey_field(&entry, PASSKEY_SCHEMA_VERSION_FIELD)
        .and_then(|value| value.parse::<u16>().ok())
        .unwrap_or(0);
    let rp_id = passkey_field(&entry, PASSKEY_RP_ID_FIELD).unwrap_or_default();
    let user_name = passkey_field(&entry, PASSKEY_USER_NAME_FIELD).unwrap_or_default();
    let user_display_name = passkey_field(&entry, PASSKEY_USER_DISPLAY_NAME_FIELD)
        .filter(|value| !value.trim().is_empty());
    let user_handle = passkey_field(&entry, PASSKEY_USER_HANDLE_FIELD).unwrap_or_default();
    let credential_id = passkey_field(&entry, PASSKEY_CREDENTIAL_ID_FIELD).unwrap_or_default();
    let algorithm = passkey_field(&entry, PASSKEY_ALGORITHM_FIELD)
        .and_then(|value| value.parse::<i32>().ok())
        .unwrap_or(0);
    let signature_counter = passkey_field(&entry, PASSKEY_SIGNATURE_COUNTER_FIELD)
        .and_then(|value| value.parse::<u32>().ok())
        .unwrap_or(0);
    let discoverable = passkey_field(&entry, PASSKEY_DISCOVERABLE_FIELD)
        .map(|value| value.eq_ignore_ascii_case("true"))
        .unwrap_or(false);
    let validation_error = passkey_metadata_validation_error(&entry, schema_version, algorithm);

    Some(PasskeyMetadata {
        entry_id: entry.id().uuid().to_string(),
        title: entry.get_title().map(ToOwned::to_owned),
        group_path,
        schema_version,
        supported: validation_error.is_none(),
        rp_id,
        user_name,
        user_display_name,
        user_handle,
        credential_id,
        algorithm,
        signature_counter,
        discoverable,
        validation_error,
    })
}

pub(super) fn passkey_field(entry: &EntryRef<'_>, field: &str) -> Option<String> {
    entry
        .fields
        .get(field)
        .map(|value| value.as_str().trim().to_string())
        .filter(|value| !value.is_empty())
}

pub(super) fn passkey_metadata_validation_error(
    entry: &EntryRef<'_>,
    schema_version: u16,
    algorithm: i32,
) -> Option<String> {
    let required = [
        PASSKEY_SCHEMA_VERSION_FIELD,
        PASSKEY_RP_ID_FIELD,
        PASSKEY_USER_HANDLE_FIELD,
        PASSKEY_USER_NAME_FIELD,
        PASSKEY_CREDENTIAL_ID_FIELD,
        PASSKEY_ALGORITHM_FIELD,
        PASSKEY_PUBLIC_KEY_FIELD,
        PASSKEY_PRIVATE_KEY_FIELD,
        PASSKEY_SIGNATURE_COUNTER_FIELD,
        PASSKEY_DISCOVERABLE_FIELD,
    ];
    for field in required {
        if passkey_field(entry, field).is_none() {
            return Some(format!("missing required field: {field}"));
        }
    }
    if passkey_field(entry, PASSKEY_SCHEMA_VERSION_FIELD)
        .is_some_and(|value| value.parse::<u16>().is_err())
    {
        return Some("invalid passkey schema version".to_string());
    }
    if schema_version != PASSKEY_SUPPORTED_SCHEMA_VERSION {
        return Some(format!(
            "unsupported passkey schema version: {schema_version}"
        ));
    }
    if passkey_field(entry, PASSKEY_ALGORITHM_FIELD)
        .is_some_and(|value| value.parse::<i32>().is_err())
    {
        return Some("invalid passkey algorithm".to_string());
    }
    if algorithm != PASSKEY_ES256_ALGORITHM {
        return Some(format!("unsupported passkey algorithm: {algorithm}"));
    }
    if passkey_field(entry, PASSKEY_SIGNATURE_COUNTER_FIELD)
        .is_some_and(|value| value.parse::<u32>().is_err())
    {
        return Some("invalid passkey signature counter".to_string());
    }
    if let Some(error) = validate_base64url_field(entry, PASSKEY_USER_HANDLE_FIELD) {
        return Some(error);
    }
    if let Some(error) = validate_base64url_field(entry, PASSKEY_CREDENTIAL_ID_FIELD) {
        return Some(error);
    }
    let public_key = match validate_base64url_field(entry, PASSKEY_PUBLIC_KEY_FIELD) {
        Some(error) => return Some(error),
        None => URL_SAFE_NO_PAD
            .decode(passkey_field(entry, PASSKEY_PUBLIC_KEY_FIELD).unwrap())
            .expect("validated passkey public key base64url"),
    };
    if VerifyingKey::from_sec1_bytes(&public_key).is_err() {
        return Some("invalid passkey public key".to_string());
    }
    if entry
        .fields
        .get(PASSKEY_PRIVATE_KEY_FIELD)
        .is_none_or(|value| !value.is_protected())
    {
        return Some("passkey private key field is not protected".to_string());
    }
    let private_key = match validate_base64url_field(entry, PASSKEY_PRIVATE_KEY_FIELD) {
        Some(error) => return Some(error),
        None => URL_SAFE_NO_PAD
            .decode(passkey_field(entry, PASSKEY_PRIVATE_KEY_FIELD).unwrap())
            .expect("validated passkey private key base64url"),
    };
    if private_key.len() != 32 {
        return Some("invalid passkey private key length".to_string());
    }
    None
}

pub(super) fn validate_base64url_field(entry: &EntryRef<'_>, field: &str) -> Option<String> {
    let value = passkey_field(entry, field)?;
    if value.contains('=') || URL_SAFE_NO_PAD.decode(value).is_err() {
        return Some(format!("invalid base64url field: {field}"));
    }
    None
}

pub(super) fn validate_base64url_value(value: &str, field: &str) -> Result<()> {
    if value.contains('=') || URL_SAFE_NO_PAD.decode(value).is_err() {
        return Err(AnahtarError::VerificationFailed(format!(
            "invalid base64url field: {field}"
        )));
    }
    Ok(())
}
