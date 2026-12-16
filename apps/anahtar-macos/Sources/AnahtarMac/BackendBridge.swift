import Foundation

@_silgen_name("anahtar_backend_status_json")
private func anahtar_backend_status_json() -> UnsafeMutablePointer<CChar>?

@_silgen_name("anahtar_generate_password_json")
private func anahtar_generate_password_json(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

@_silgen_name("anahtar_create_vault_json")
private func anahtar_create_vault_json(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

@_silgen_name("anahtar_unlock_vault_json")
private func anahtar_unlock_vault_json(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

@_silgen_name("anahtar_unlock_snapshot_json")
private func anahtar_unlock_snapshot_json(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

@_silgen_name("anahtar_search_entries_json")
private func anahtar_search_entries_json(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

@_silgen_name("anahtar_show_entry_json")
private func anahtar_show_entry_json(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

@_silgen_name("anahtar_totp_code_json")
private func anahtar_totp_code_json(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

@_silgen_name("anahtar_list_groups_json")
private func anahtar_list_groups_json(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

@_silgen_name("anahtar_list_passkeys_json")
private func anahtar_list_passkeys_json(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

@_silgen_name("anahtar_assert_passkey_json")
private func anahtar_assert_passkey_json(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

@_silgen_name("anahtar_create_passkey_json")
private func anahtar_create_passkey_json(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?


@_silgen_name("anahtar_audit_vault_json")
private func anahtar_audit_vault_json(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

@_silgen_name("anahtar_add_entry_json")
private func anahtar_add_entry_json(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

@_silgen_name("anahtar_edit_entry_json")
private func anahtar_edit_entry_json(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

@_silgen_name("anahtar_delete_entry_json")
private func anahtar_delete_entry_json(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

@_silgen_name("anahtar_add_group_json")
private func anahtar_add_group_json(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

@_silgen_name("anahtar_rename_group_json")
private func anahtar_rename_group_json(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

@_silgen_name("anahtar_delete_group_json")
private func anahtar_delete_group_json(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

@_silgen_name("anahtar_empty_recycle_bin_json")
private func anahtar_empty_recycle_bin_json(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

@_silgen_name("anahtar_trash_entry_json")
private func anahtar_trash_entry_json(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

@_silgen_name("anahtar_move_entry_json")
private func anahtar_move_entry_json(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

@_silgen_name("anahtar_string_free")
private func anahtar_string_free(_ ptr: UnsafeMutablePointer<CChar>?)

struct BackendStatus: Decodable {
    let status: String
    let version: String
    let service: String
}

struct VaultRequest: Codable {
    let path: String
    let password: String
    let key_file: String?
}

struct CreateVaultRequest: Codable {
    let path: String
    let password: String
}

struct PasswordGeneratorFfiRequest: Encodable {
    let length: Int
    let include_digits: Bool
    let include_symbols: Bool
    let exclude_ambiguous: Bool
}

struct GeneratedPassword: Decodable {
    let password: String
    let length: Int
}

struct PasswordGeneratorFfiOptions: Codable {
    let length: Int
    let include_digits: Bool
    let include_symbols: Bool
    let exclude_ambiguous: Bool
}

struct VaultSnapshot: Decodable {
    let entries: [EntrySummary]
    /// Non-secret details (no password, protected fields masked) for instant selection.
    let details: [EntryDetail]
    let groups: [GroupSummary]
    let passkeys: [PasskeyMetadata]
    let recycle_bin_group_id: String?
}

struct SearchRequest: Codable {
    let path: String
    let password: String
    let key_file: String?
    let query: String
}

struct ShowEntryRequest: Codable {
    let path: String
    let password: String
    let key_file: String?
    let selector_kind: String
    let selector_value: String
    let reveal_password: Bool
}

struct TotpRequest: Codable {
    let path: String
    let password: String
    let key_file: String?
    let selector_kind: String
    let selector_value: String
}


struct AddEntryInput: Codable {
    let group_path: String
    let title: String
    let username: String?
    let password: String?
    let url: String?
    let notes: String?
    let password_generator_options: PasswordGeneratorFfiOptions?
}

struct EditEntryInput: Codable {
    let title: String?
    let username: String?
    let password: String?
    let url: String?
    let notes: String?
    let password_generator_options: PasswordGeneratorFfiOptions?
    /// Set to move the entry in the same save as the field edits.
    let group_path: String?
}

struct AddEntryFfiRequest: Codable {
    let path: String
    let password: String
    let key_file: String?
    let entry: AddEntryInput
    let backup_dir: String?
    let no_backup: Bool
}

struct EditEntryFfiRequest: Codable {
    let path: String
    let password: String
    let key_file: String?
    let entry_id: String
    let entry: EditEntryInput
    let backup_dir: String?
    let no_backup: Bool
}

struct EntryIdFfiRequest: Codable {
    let path: String
    let password: String
    let key_file: String?
    let entry_id: String
    let backup_dir: String?
    let no_backup: Bool
}

struct VaultWriteFfiRequest: Codable {
    let path: String
    let password: String
    let key_file: String?
    let backup_dir: String?
    let no_backup: Bool
}

struct GroupFfiRequest: Codable {
    let path: String
    let password: String
    let key_file: String?
    let group_path: String
    let backup_dir: String?
    let no_backup: Bool
}

struct RenameGroupFfiRequest: Codable {
    let path: String
    let password: String
    let key_file: String?
    let group_path: String
    let new_name: String
    let backup_dir: String?
    let no_backup: Bool
}

struct MoveEntryFfiRequest: Codable {
    let path: String
    let password: String
    let key_file: String?
    let entry_id: String
    let group_path: String
    let backup_dir: String?
    let no_backup: Bool
}

struct PasskeyMetadata: Decodable, Identifiable {
    var id: String { entry_id }
    let entry_id: String
    let title: String?
    let group_path: String
    let schema_version: Int
    let supported: Bool
    let rp_id: String
    let user_name: String
    let user_display_name: String?
    let user_handle: String
    let credential_id: String
    let algorithm: Int
    let signature_counter: Int
    let discoverable: Bool
    let validation_error: String?
}

struct PasskeyCreateInput: Codable {
    let group_path: String
    let title: String
    let rp_id: String
    let user_name: String
    let user_display_name: String?
    let user_handle: String?
    let credential_id: String?
    let discoverable: Bool
}

struct PasskeyCreateFfiRequest: Codable {
    let path: String
    let password: String
    let key_file: String?
    let passkey: PasskeyCreateInput
    let backup_dir: String?
    let no_backup: Bool
}

struct PasskeyAssertionFfiRequest: Codable {
    let path: String
    let password: String
    let key_file: String?
    let rp_id: String
    let origin: String
    let challenge: String
    let credential_id: String?
    let client_data_json: String?
    let backup_dir: String?
    let no_backup: Bool
}

struct PasskeyAssertionResponse: Decodable {
    let credential_id: String
    let authenticator_data: String
    let client_data_json: String
    let signature: String
    let user_handle: String?
    let signature_counter: Int
}

struct EntrySummary: Decodable, Identifiable, Hashable {
    let id: String
    let group_path: String
    let title: String?
    let username: String?
    let url: String?
}

struct EntryDetail: Decodable, Identifiable {
    let id: String
    let group_path: String
    let title: String?
    let username: String?
    let url: String?
    let notes: String?
    let has_totp: Bool
    let password: String?
    let password_generator_options: PasswordGeneratorFfiOptions?
    let custom_fields: [CustomField]
}

struct CustomField: Decodable, Identifiable {
    var id: String { key }
    let key: String
    let value: String
    let protected: Bool
}

struct GroupSummary: Decodable, Identifiable, Hashable {
    let id: String
    let path: String
    let name: String
    let entry_count: Int
    let child_group_count: Int
}

struct TotpCode: Decodable {
    let code: String
    let valid_for_seconds: UInt64
    let period_seconds: UInt64
}


struct WriteReport: Decodable {
    let operation: String
    let backup_path: String?
    let final_target_path: String?
    let changed_entry_id: String?
}

struct AuditFinding: Decodable, Identifiable {
    var id: String { "\(kind)-\(entry_id)-\(message)" }
    let kind: String
    let entry_id: String
    let title: String?
    let group_path: String
    let message: String
}

struct AuditReport: Decodable {
    let findings: [AuditFinding]
}

struct BackendError: Decodable, Error {
    let kind: String
    let message: String
}

private struct FfiResponse<T: Decodable>: Decodable {
    let ok: Bool
    let data: T?
    let error: BackendError?
}

/// The vault file changed on disk (sync client, another app) since Anahtar last loaded it.
struct VaultChangedError: LocalizedError {
    var errorDescription: String? { L10n.text("error.vault_changed") }
}

enum BackendBridgeError: LocalizedError {
    case nullResponse
    case backend(BackendError)
    case missingData

    var errorDescription: String? {
        switch self {
        case .nullResponse:
            return L10n.text("error.no_response")
        case .backend(let error):
            switch error.kind {
            case "unlock_failed": return L10n.text("error.unlock")
            case "generation_failed": return L10n.text("error.password_generation")
            case "create_failed": return L10n.text("error.create")
            case "read_failed": return L10n.text("error.read")
            case "write_failed": return L10n.text("error.write")
            case "group_failed": return L10n.text("error.group")
            case "totp_failed": return L10n.text("error.code")
            case "audit_failed": return L10n.text("error.security_check")
            case "assertion_failed": return L10n.text("error.browser_signin")
            default: return L10n.text("error.no_response")
            }
        case .missingData:
            return L10n.text("error.incomplete_response")
        }
    }
}

/// Holds no mutable state beyond the coders; AppModel only calls it from one serial queue.
final class BackendBridge: @unchecked Sendable {
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    func backendStatus() throws -> BackendStatus {
        try decodeResponse(anahtar_backend_status_json())
    }

    func generatePassword(_ request: PasswordGeneratorFfiRequest) throws -> GeneratedPassword {
        try call(request, anahtar_generate_password_json)
    }

    func createVault(_ request: CreateVaultRequest) throws -> VaultSnapshot {
        try call(request, anahtar_create_vault_json)
    }

    func unlockVault(_ request: VaultRequest) throws -> [EntrySummary] {
        try call(request, anahtar_unlock_vault_json)
    }

    func unlockSnapshot(_ request: VaultRequest) throws -> VaultSnapshot {
        try call(request, anahtar_unlock_snapshot_json)
    }

    func searchEntries(_ request: SearchRequest) throws -> [EntrySummary] {
        try call(request, anahtar_search_entries_json)
    }

    func showEntry(_ request: ShowEntryRequest) throws -> EntryDetail {
        try call(request, anahtar_show_entry_json)
    }

    func totpCode(_ request: TotpRequest) throws -> TotpCode {
        try call(request, anahtar_totp_code_json)
    }


    func auditVault(_ request: VaultRequest) throws -> AuditReport {
        try call(request, anahtar_audit_vault_json)
    }

    func addEntry(_ request: AddEntryFfiRequest) throws -> WriteReport {
        try call(request, anahtar_add_entry_json)
    }

    func editEntry(_ request: EditEntryFfiRequest) throws -> WriteReport {
        try call(request, anahtar_edit_entry_json)
    }

    func deleteEntry(_ request: EntryIdFfiRequest) throws -> WriteReport {
        try call(request, anahtar_delete_entry_json)
    }

    func addGroup(_ request: GroupFfiRequest) throws -> WriteReport {
        try call(request, anahtar_add_group_json)
    }

    func renameGroup(_ request: RenameGroupFfiRequest) throws -> WriteReport {
        try call(request, anahtar_rename_group_json)
    }

    func deleteGroup(_ request: GroupFfiRequest) throws -> WriteReport {
        try call(request, anahtar_delete_group_json)
    }

    func trashEntry(_ request: EntryIdFfiRequest) throws -> WriteReport {
        try call(request, anahtar_trash_entry_json)
    }

    func emptyRecycleBin(_ request: VaultWriteFfiRequest) throws -> WriteReport {
        try call(request, anahtar_empty_recycle_bin_json)
    }

    func moveEntry(_ request: MoveEntryFfiRequest) throws -> WriteReport {
        try call(request, anahtar_move_entry_json)
    }

    func listPasskeys(_ request: VaultRequest) throws -> [PasskeyMetadata] {
        try call(request, anahtar_list_passkeys_json)
    }

    func createPasskey(_ request: PasskeyCreateFfiRequest) throws -> WriteReport {
        try call(request, anahtar_create_passkey_json)
    }

    func assertPasskey(_ request: PasskeyAssertionFfiRequest) throws -> PasskeyAssertionResponse {
        try call(request, anahtar_assert_passkey_json)
    }

    func listGroups(_ request: VaultRequest) throws -> [GroupSummary] {
        try call(request, anahtar_list_groups_json)
    }

    private func call<Request: Encodable, Response: Decodable>(
        _ request: Request,
        _ function: (UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?
    ) throws -> Response {
        let data = try encoder.encode(request)
        let json = String(decoding: data, as: UTF8.self)
        return try json.withCString { cString in
            try decodeResponse(function(cString))
        }
    }

    private func decodeResponse<T: Decodable>(_ ptr: UnsafeMutablePointer<CChar>?) throws -> T {
        guard let ptr else {
            throw BackendBridgeError.nullResponse
        }
        defer { anahtar_string_free(ptr) }

        let json = String(cString: ptr)
        let data = Data(json.utf8)
        let response = try decoder.decode(FfiResponse<T>.self, from: data)
        if response.ok, let data = response.data {
            return data
        }
        if let error = response.error {
            throw BackendBridgeError.backend(error)
        }
        throw BackendBridgeError.missingData
    }
}
