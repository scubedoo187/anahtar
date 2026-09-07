use anahtar_core::{generate_password as generate_core_password, PasswordGeneratorOptions};
use anyhow::Result;

pub fn generate_password(length: usize) -> Result<String> {
    Ok(generate_core_password(PasswordGeneratorOptions {
        length,
        ..PasswordGeneratorOptions::default()
    })?
    .password)
}

#[cfg(test)]
mod tests {
    use super::generate_password;

    #[test]
    fn generated_password_has_requested_length_and_all_character_classes() {
        let password = generate_password(32).unwrap();
        assert_eq!(password.len(), 32);
        assert!(password.bytes().any(|byte| byte.is_ascii_lowercase()));
        assert!(password.bytes().any(|byte| byte.is_ascii_uppercase()));
        assert!(password.bytes().any(|byte| byte.is_ascii_digit()));
        assert!(password.bytes().any(|byte| !byte.is_ascii_alphanumeric()));
    }

    #[test]
    fn generated_password_rejects_invalid_length() {
        assert!(generate_password(7).is_err());
        assert!(generate_password(257).is_err());
    }
}
