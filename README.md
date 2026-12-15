# otel_semconv: OpenTelemetry semantic conventions in DuckDB

OpenTelemetry renames attributes and metrics between releases:
`http.status_code` became `http.response.status_code`, and `http.method` became
`http.request.method`. Producers move at different speeds, so one table of
telemetry often holds both names, and a query that uses only one misses the rest.

Some renames are more than renames. `http.server.duration` is in milliseconds,
while its successor `http.server.request.duration` is in seconds. `db.statement`
could hold a raw query with its values, while its successor `db.query.text` is
sanitized by default. Merging those silently gives wrong answers.

This extension gives DuckDB the conventions as data, and a safe way to read
attributes across renames. It never rewrites your data.

```sql
INSTALL otel_semconv FROM community;
LOAD otel_semconv;
```

## `otel_semconv_attr(attributes, key)`

The value of `key` in a JSON object, as text. When `key` is absent, it reads an
older OpenTelemetry name for `key`, but only when that rename kept the type and
has no caveat.

```sql
SELECT otel_semconv_attr(span_attributes, 'http.response.status_code') AS status, count(*)
FROM spans
GROUP BY status;
```

| Input | `otel_semconv_attr(…, 'http.response.status_code')` |
|---|---|
| `{"http.response.status_code": 200}` | `200` |
| `{"http.status_code": 500}` | `500` |
| `{"http.response.status_code": 200, "http.status_code": 500}` | `200` |
| `{}` | `NULL` |

`otel_semconv_attr('{"db.statement": "…"}', 'db.query.text')` is `NULL`: that rename
has a caveat, so the old value is not presented as the new one. A key the
conventions do not define is a plain lookup.

## `otel_semconv()`

One row per attribute and metric, from the official
[registry](https://github.com/open-telemetry/semantic-conventions/tree/main/model)
and every rename in the published
[schema file](https://opentelemetry.io/docs/specs/otel/schemas/).

The GenAI conventions (`gen_ai.*`, `mcp.*`, `a2a.*`, `openai.*`,
`aws.bedrock.*`) moved to their own
[registry](https://github.com/open-telemetry/semantic-conventions-genai), and
the core registry keeps only deprecated copies of them. Their definitions come
from the GenAI registry instead, so `gen_ai.tool.name` is current and newer
keys such as `gen_ai.skill.name` are known.

| Column | Meaning |
|---|---|
| `kind` | `attribute` or `metric` |
| `name` | Attribute key or metric name |
| `type` | Attribute value type |
| `unit` | Metric unit |
| `instrument` | Metric instrument |
| `stability` | `stable`, `development`, and so on |
| `brief` | First line of the definition |
| `deprecated` | Why it is deprecated, such as `renamed` |
| `renamed_to` | Its current name, when renamed |
| `caveat` | Why old and new values are not interchangeable, when they are not |
| `semconv_version` | The release that defines it: `1.45.0`, or `genai-0.1.0` for the GenAI conventions |

```sql
-- Which keys in my data are deprecated, and what replaces them?
SELECT k AS key, s.renamed_to, s.caveat
FROM (SELECT DISTINCT unnest(json_keys(span_attributes)) AS k FROM spans)
JOIN otel_semconv() s ON s.kind = 'attribute' AND s.name = k
WHERE s.deprecated IS NOT NULL;
```

A caveat comes from the registry when a rename changes the type or unit, and
from [`caveats.json`](crates/registry/src/data/caveats.json) when the meaning
changes in a way the registry does not record. A rename whose old definition the
registry no longer has gets a caveat too, because it cannot be checked.

This release bundles semantic conventions **1.45.0** and GenAI conventions
**0.1.0**: 1,104 attributes, 612 metrics and 302 renames. 128 of the
definitions come from the GenAI registry.

## Use it without the extension

The data and the SQL bodies of both macros live in the
[`otel-semconv-registry`](crates/registry) crate, which has no DuckDB dependency. An
application that links DuckDB itself can create the same macros:
[sigiro](https://sigiro.com) does.

## Updating the conventions

```sh
scripts/update-otel-semconv.sh 1.46.0 0.2.0   # core release, GenAI release
```

Both default to the latest release. Pick a GenAI release built on the same core
release (its `model/manifest.yaml` names it). The script reads both registries'
YAML and the core schema file and rewrites
`crates/registry/src/data/registry.json`. Needs `git`, `curl`, `jq` and `yq`.

## Building

```sh
git clone --recurse-submodules https://github.com/akshatagarwl/duckdb-otel-semconv
make configure
make debug
make test
duckdb -unsigned -cmd "LOAD 'build/debug/extension/otel_semconv/otel_semconv.duckdb_extension';"
```

Built from DuckDB's [Rust extension template](https://github.com/duckdb/extension-template-rs)
on the C API, for DuckDB v2.0.1.

## License

MIT
