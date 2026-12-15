#!/usr/bin/env bash
# Regenerates crates/registry/src/data/registry.json from the OpenTelemetry semantic
# conventions: attribute and metric definitions from the registry YAML, and the
# full rename history from the published schema file, which also lists renames
# the registry no longer carries.
#
# The GenAI conventions (gen_ai.*, mcp.*, a2a.*, openai.*, aws.bedrock.*) live in
# their own repository, semantic-conventions-genai, and the core registry only
# keeps their old definitions as deprecated. Its definitions replace the core
# entries of the same name, and record their own release in `version`.
#
# Usage: scripts/update-otel-semconv.sh [version] [genai-version]
set -euo pipefail
latest() { curl -fsSL "https://api.github.com/repos/open-telemetry/$1/releases/latest" | jq -r .tag_name; }
version="${1:-$(latest semantic-conventions)}"
version="${version#v}"
genai="${2:-$(latest semantic-conventions-genai)}"
genai="${genai#v}"
out="$(cd "$(dirname "$0")/.." && pwd)/crates/registry/src/data/registry.json"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

clone() {
  git clone -q --depth 1 --branch "v$2" --filter=blob:none --sparse \
    "https://github.com/open-telemetry/$1" "$work/$1"
  git -C "$work/$1" sparse-checkout set model
}
clone semantic-conventions "$version"
clone semantic-conventions-genai "$genai"
curl -fsSL "https://opentelemetry.io/schemas/$version" > "$work/schema.yaml"

# yq only converts YAML to JSON; jq does the rest, because yq drops objects
# whose fields are missing.
yaml() { find "$1" -name '*.yaml' -print0 | sort -z | xargs -0 -n1 yq -o=json -I0 .; }
yaml "$work/semantic-conventions/model" > "$work/model.json"
yaml "$work/semantic-conventions-genai/model" > "$work/genai.json"
yq -o=json -I0 . "$work/schema.yaml" > "$work/schema.json"

# The core registry nests attributes and metrics in `groups` and names them
# `id` and `metric_name`; the GenAI registry uses the newer `definition/2`
# format, with top-level `attributes` (`key`) and `metrics` (`name`).
# An enum's type is the type of its member values. `deprecated` is an object
# (`reason`, `renamed_to`) or, in older entries, a string.
defs='
  def deprecation: {
    renamed_to: (.deprecated | if type == "object" then .renamed_to else null end),
    deprecated: (.deprecated | if type == "object" then .reason elif . then "uncategorized" else null end)};
  def attribute($name): {
    name: $name,
    type: (if (.type | type) == "string" then .type
           else (.type.members[0].value | if type == "number" then "int" else "string" end) end),
    stability, brief} + deprecation;
  def metric($name): {name: $name, instrument, unit, stability, brief} + deprecation;
  {attributes: [.[] | (.groups[]? | select(.attributes) | .attributes[] | select(.id) | attribute(.id)),
                      (.attributes[]? | select(.key) | attribute(.key))],
   metrics: [.[] | (.groups[]? | select(.type == "metric") | metric(.metric_name)),
                   (.metrics[]? | select(.name) | metric(.name))]}'
jq -s "$defs" "$work/model.json" > "$work/core.defs.json"
jq -s "$defs" "$work/genai.json" > "$work/genai.defs.json"
jq '[.versions[] | .. | objects | .rename_attributes?.attribute_map // empty | to_entries[]]' \
  "$work/schema.json" > "$work/attribute_renames.json"
jq '[.versions[] | .. | objects | .rename_metrics // empty | to_entries[]]' \
  "$work/schema.json" > "$work/metric_renames.json"

jq -n --arg version "$version" --arg genai "genai-$genai" \
  --slurpfile core "$work/core.defs.json" --slurpfile g "$work/genai.defs.json" \
  --slurpfile ar "$work/attribute_renames.json" --slurpfile mr "$work/metric_renames.json" '
  def brief: (. // "" | split("\n")[0] | .[0:200]);
  def by_name($kind): map({key: .name, value: (. + {kind: $kind, brief: (.brief | brief)})}) | from_entries;
  def merge($defs; $genai_defs; $renames; $kind):
    ($defs | by_name($kind)) + ($genai_defs | by_name($kind) | map_values(. + {version: $genai}))
    | reduce ($renames[] | select(.key != .value)) as $r (.;
        if .[$r.key] then .[$r.key].renamed_to //= $r.value
        else .[$r.key] = {name: $r.key, kind: $kind, renamed_to: $r.value, deprecated: "renamed", brief: ""} end)
    | [.[]];
  {version: $version,
     entries: (merge($core[0].attributes; $g[0].attributes; $ar[0]; "attribute")
               + merge($core[0].metrics; $g[0].metrics; $mr[0]; "metric")
               | unique_by([.kind, .name])
               | map(with_entries(select(.value != null))))}
' > "$out"
echo "wrote $out: $(jq '.entries | length' "$out") entries for semantic conventions $version and GenAI $genai"
