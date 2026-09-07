use crate::{AnahtarError, Result};
use rand::{rngs::OsRng, seq::SliceRandom, Rng};
use serde::{Deserialize, Serialize};

pub const DEFAULT_PASSWORD_LENGTH: usize = 32;
pub const MIN_PASSWORD_LENGTH: usize = 8;
pub const MAX_PASSWORD_LENGTH: usize = 256;

const LOWER: &[u8] = b"abcdefghijklmnopqrstuvwxyz";
const UPPER: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZ";
const DIGITS: &[u8] = b"0123456789";
const SYMBOLS: &[u8] = b"!@#$%^&*()-_=+[]{};:,.?/";
const AMBIGUOUS: &[u8] = b"Il1Oo0";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case", deny_unknown_fields)]
pub struct PasswordGeneratorOptions {
    pub length: usize,
    pub include_digits: bool,
    pub include_symbols: bool,
    pub exclude_ambiguous: bool,
}

impl Default for PasswordGeneratorOptions {
    fn default() -> Self {
        Self {
            length: DEFAULT_PASSWORD_LENGTH,
            include_digits: true,
            include_symbols: true,
            exclude_ambiguous: false,
        }
    }
}

#[derive(Clone, PartialEq, Eq, Serialize)]
pub struct GeneratedPassword {
    pub password: String,
    pub length: usize,
}

pub fn generate_password(options: PasswordGeneratorOptions) -> Result<GeneratedPassword> {
    let mut rng = OsRng;
    generate_password_with_rng(options, &mut rng)
}

pub fn validate_password_generator_options(options: PasswordGeneratorOptions) -> Result<()> {
    if !(MIN_PASSWORD_LENGTH..=MAX_PASSWORD_LENGTH).contains(&options.length) {
        return Err(AnahtarError::InvalidPasswordGeneratorOptions(format!(
            "length must be between {MIN_PASSWORD_LENGTH} and {MAX_PASSWORD_LENGTH}"
        )));
    }
    Ok(())
}

fn generate_password_with_rng<R: Rng + ?Sized>(
    options: PasswordGeneratorOptions,
    rng: &mut R,
) -> Result<GeneratedPassword> {
    validate_password_generator_options(options)?;
    let mut classes = vec![filtered_class(LOWER, options.exclude_ambiguous)?];
    classes.push(filtered_class(UPPER, options.exclude_ambiguous)?);
    if options.include_digits {
        classes.push(filtered_class(DIGITS, options.exclude_ambiguous)?);
    }
    if options.include_symbols {
        classes.push(filtered_class(SYMBOLS, options.exclude_ambiguous)?);
    }

    let alphabet = classes.concat();
    let mut bytes = Vec::with_capacity(options.length);
    for class in &classes {
        bytes.push(choose(class, rng)?);
    }
    while bytes.len() < options.length {
        bytes.push(choose(&alphabet, rng)?);
    }
    bytes.shuffle(rng);

    Ok(GeneratedPassword {
        password: String::from_utf8(bytes).map_err(|_| {
            AnahtarError::InvalidPasswordGeneratorOptions("password alphabet must be ASCII".into())
        })?,
        length: options.length,
    })
}

fn filtered_class(class: &[u8], exclude_ambiguous: bool) -> Result<Vec<u8>> {
    let filtered = class
        .iter()
        .copied()
        .filter(|byte| !exclude_ambiguous || !AMBIGUOUS.contains(byte))
        .collect::<Vec<_>>();
    if filtered.is_empty() {
        return Err(AnahtarError::InvalidPasswordGeneratorOptions(
            "password character class is empty".into(),
        ));
    }
    Ok(filtered)
}

fn choose<R: Rng + ?Sized>(class: &[u8], rng: &mut R) -> Result<u8> {
    class.choose(rng).copied().ok_or_else(|| {
        AnahtarError::InvalidPasswordGeneratorOptions("password character class is empty".into())
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use rand::rngs::mock::StepRng;

    #[test]
    fn default_password_has_requested_length_and_every_default_class() {
        let password = generate_password(PasswordGeneratorOptions::default()).unwrap();
        assert_eq!(password.length, DEFAULT_PASSWORD_LENGTH);
        assert_eq!(password.password.len(), DEFAULT_PASSWORD_LENGTH);
        assert!(password.password.bytes().any(|byte| LOWER.contains(&byte)));
        assert!(password.password.bytes().any(|byte| UPPER.contains(&byte)));
        assert!(password.password.bytes().any(|byte| DIGITS.contains(&byte)));
        assert!(password
            .password
            .bytes()
            .any(|byte| SYMBOLS.contains(&byte)));
    }

    #[test]
    fn options_control_allowed_alphabet_and_required_classes() {
        let options = PasswordGeneratorOptions {
            length: 12,
            include_digits: false,
            include_symbols: false,
            exclude_ambiguous: true,
        };
        let mut rng = StepRng::new(0, 1);
        let generated = generate_password_with_rng(options, &mut rng).unwrap();
        assert_eq!(generated.password.len(), 12);
        assert!(generated
            .password
            .bytes()
            .all(|byte| LOWER.contains(&byte) || UPPER.contains(&byte)));
        assert!(generated.password.bytes().any(|byte| LOWER.contains(&byte)));
        assert!(generated.password.bytes().any(|byte| UPPER.contains(&byte)));
        assert!(generated
            .password
            .bytes()
            .all(|byte| !AMBIGUOUS.contains(&byte)));
    }

    #[test]
    fn ambiguous_exclusion_covers_every_enabled_class() {
        let options = PasswordGeneratorOptions {
            length: 64,
            include_digits: true,
            include_symbols: true,
            exclude_ambiguous: true,
        };
        let mut rng = StepRng::new(0, 1);
        let generated = generate_password_with_rng(options, &mut rng).unwrap();
        assert!(generated
            .password
            .bytes()
            .all(|byte| !AMBIGUOUS.contains(&byte)));
        assert!(generated
            .password
            .bytes()
            .any(|byte| DIGITS.contains(&byte)));
        assert!(generated
            .password
            .bytes()
            .any(|byte| SYMBOLS.contains(&byte)));
    }

    #[test]
    fn options_use_the_stable_ffi_field_names() {
        let json = serde_json::to_string(&PasswordGeneratorOptions::default()).unwrap();
        assert!(json.contains("\"include_digits\""));
        assert!(json.contains("\"include_symbols\""));
        assert!(json.contains("\"exclude_ambiguous\""));
        assert!(serde_json::from_str::<PasswordGeneratorOptions>(&json).is_ok());
    }

    #[test]
    fn rejects_lengths_outside_the_supported_range() {
        for length in [MIN_PASSWORD_LENGTH - 1, MAX_PASSWORD_LENGTH + 1] {
            let result = generate_password(PasswordGeneratorOptions {
                length,
                ..PasswordGeneratorOptions::default()
            });
            assert!(matches!(
                result,
                Err(AnahtarError::InvalidPasswordGeneratorOptions(_))
            ));
        }
    }
}
