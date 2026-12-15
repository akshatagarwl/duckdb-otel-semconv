#!/usr/bin/env bash
# Regenerates crates/registry/src/data/registry.json from the OpenTelemetry semantic
# conventions: attribute and metric definitions from the registry YAML, and the
# full rename history from the published schema file, which also lists renames
# the registry no longer carries. Usage: scripts/update-otel-semconv.sh [version]
set -euo pipefail
version="${1:-$(curl -fsSL https://api.github.com/repos/open-telemetry/semantic-conventions/releases/latest | jq -r .tag_name)}"
version="${version#v}"
out="$(cd "$(dirname "$0")/.." && pwd)/crates/registry/src/data/registry.json"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

git clone -q --depth 1 --branch "v$version" --filter=blob:none --sparse \
  https://github.com/open-telemetry/semantic-conventions "$work/repo"
git -C "$work/repo" sparse-checkout set model
curl -fsSL "https://opentelemetry.io/schemas/$version" > "$work/schema.yaml"

# yq only converts YAML to JSON; jq does the rest, because yq drops objects
# whose fields are missing.
find "$work/repo/model" -name '*.yaml' -print0 | sort -z |
  xargs -0 -n1 yq -o=json -I0 . > "$work/model.json"
yq -o=json -I0 . "$work/schema.yaml" > "$work/schema.json"

# Files in the older format nest attributes and metrics in `groups` and name
# them `id` and `metric_name`; files in the `definition/2` format have
# top-level `attributes` (`key`) and `metrics` (`name`). The registry mixes both.
# An enum's type is the type of its member values. `deprecated` is an object
# (`reason`, `renamed_to`) or, in older entries, a string.
jq -s '
  def deprecation: {
    renamed_to: (.deprecated | if type == "object" then .renamed_to else null end),
    deprecated: (.deprecated | if type == "object" then .reason elif . then "uncategorized" else null end)};
  def attribute($name): {
    name: $name,
    type: (if (.type | type) == "string" then .type
           else (.type.members[0].value | if type == "number" then "int" else "string" end) end),
    stability, brief} + deprecation;
  [.[] | (.groups[]? | select(.attributes) | .attributes[] | select(.id) | attribute(.id)),
         (.attributes[]? | select(.key) | attribute(.key))]' \
  "$work/model.json" > "$work/attributes.json"
jq -s '
  def metric($name): {name: $name, instrument, unit, stability, brief,
    renamed_to: (.deprecated | if type == "object" then .renamed_to else null end),
    deprecated: (.deprecated | if type == "object" then .reason elif . then "uncategorized" else null end)};
  [.[] | (.groups[]? | select(.type == "metric") | metric(.metric_name)),
         (.metrics[]? | select(.name) | metric(.name))]' \
  "$work/model.json" > "$work/metrics.json"
jq '[.versions[] | .. | objects | .rename_attributes?.attribute_map // empty | to_entries[]]' \
  "$work/schema.json" > "$work/attribute_renames.json"
jq '[.versions[] | .. | objects | .rename_metrics // empty | to_entries[]]' \
  "$work/schema.json" > "$work/metric_renames.json"

jq -n --arg version "$version" \
  --slurpfile a "$work/attributes.json" --slurpfile m "$work/metrics.json" \
  --slurpfile ar "$work/attribute_renames.json" --slurpfile mr "$work/metric_renames.json" '
  def brief: (. // "" | split("\n")[0] | .[0:200]);
  def merge($defs; $renames; $kind):
    ($defs | map({key: .name, value: (. + {kind: $kind, brief: (.brief | brief)})}) | from_entries) as $by
    | reduce ($renames[] | select(.key != .value)) as $r ($by;
        if .[$r.key] then .[$r.key].renamed_to //= $r.value
        else .[$r.key] = {name: $r.key, kind: $kind, renamed_to: $r.value, deprecated: "renamed", brief: ""} end)
    | [.[]];
  {version: $version,
   entries: (merge($a[0]; $ar[0]; "attribute") + merge($m[0]; $mr[0]; "metric")
             | unique_by([.kind, .name])
             | map(with_entries(select(.value != null))))}
' > "$out"
echo "wrote $out: $(jq '.entries | length' "$out") entries for semantic conventions $version"
