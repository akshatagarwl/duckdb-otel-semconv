//! `otel_semconv`: the OpenTelemetry semantic conventions in DuckDB.
//!
//! | Macro | Kind | Try it |
//! |---|---|---|
//! | `otel_semconv()` | table | `FROM otel_semconv() WHERE name = 'http.status_code'` |
//! | `otel_semconv_attr(attributes, key)` | scalar | `SELECT otel_semconv_attr(span_attributes, 'http.response.status_code')` |
//!
//! Both are SQL macros built from [`otel_semconv_registry::REGISTRY`], so they need no
//! callbacks and run on DuckDB's own JSON functions.

use duckdb_neo::{
    Result,
    extension::Extension,
    macro_function::{MacroBody, MacroFunctionBuilder},
    signature::{FunctionDocumentationBuilder, FunctionParameter, SignatureBuilder},
    types::Any,
};
use otel_semconv_registry::{ATTR_MACRO, ATTR_PARAMS, REGISTRY, TABLE_MACRO};

/// The category both macros are documented under in `duckdb_functions()`.
pub const CATEGORY: &str = "otel_semconv";

/// Register everything the extension provides.
pub fn register(extension: &Extension) -> Result<()> {
    let registry = &*REGISTRY;
    MacroFunctionBuilder::new(
        TABLE_MACRO,
        SignatureBuilder::new().documentation(
            FunctionDocumentationBuilder::new()
                .description(format!(
                    "The OpenTelemetry semantic conventions {}: one row per attribute or metric, \
                     with its type or unit, stability, deprecation, current name and, when a rename \
                     is not a pure rename, a caveat.",
                    registry.version
                ))
                .add_example(
                    "Renames",
                    "FROM otel_semconv() WHERE renamed_to IS NOT NULL",
                )
                .add_category(CATEGORY),
        ),
        MacroBody::Table(registry.table_macro_body()),
    )
    .register(extension)?;

    let [attributes, key] = ATTR_PARAMS;
    MacroFunctionBuilder::new(
        ATTR_MACRO,
        SignatureBuilder::new()
            .param(FunctionParameter::new::<Any>(attributes))
            .param(FunctionParameter::new::<Any>(key))
            .documentation(
                FunctionDocumentationBuilder::new()
                    .description(
                        "The value of an attribute in a JSON object, as text: under `key`, or else \
                         under an older OpenTelemetry name for it whose rename kept the type and has \
                         no caveat. Renames that change a unit or meaning are never merged.",
                    )
                    .add_example(
                        "Old and new HTTP status",
                        "SELECT otel_semconv_attr('{\"http.status_code\": 404}', 'http.response.status_code')",
                    )
                    .add_category(CATEGORY),
            ),
        MacroBody::Scalar(registry.attr_macro_body()),
    )
    .register(extension)
}
