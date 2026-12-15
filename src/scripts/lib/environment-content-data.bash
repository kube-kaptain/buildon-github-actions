#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# environment-content-data.bash - The record an environment or run-platform
# build ships of what is in the manifest set it deploys, so that other things
# can judge a cluster against it.
#
# The record is ConfigMaps in the run's namespace: one index, and one or more
# parts that the index names. In the tree they are the files of one dir at the
# top, kaptain-environment-content-data, which holds nothing else. Their
# documents are defined by the schemas in src/schemas/environment-content-data,
# which this validates against.
#
# What a manifest belongs to comes from where it sits in the tree, and what it
# is comes from its kind. Nothing is read from labels or annotations: a run
# holds manifests from anywhere, in formats the build does not control.
#
#   - A top-level dir is one unit, with everything under it at any depth.
#   - Unless it is a product: then a second-level dir that carries Kaptain
#     lineage data is a unit of its own, and one that does not is just how the
#     product arranges itself.
#   - A loose manifest at the top is a unit of its own, named for its file.
#   - Every resource is listed, whatever its kind. A kind in the enrichment
#     file (src/data/content-data-kinds) has more recorded about it.
#
# A part's name ends in a checksum of the part, from the same pass that names
# every other checksummed resource, and a part is immutable. So one name is
# only ever one content, and a part is read once per name. A part therefore
# holds nothing that changes from one release to the next unless what it
# describes changed: the run's version is in the index only.
#
# The build names the parts, unless a part is not final until the deploy: a
# Secret that gets its checksum name there (checksumSecretsTiming: deploy) is
# listed under its marker, and the deploy's pass writes the name it gives the
# Secret wherever the marker is, the part included. The parts are then left
# under their own markers for the deploy to name after the Secrets.
#
# The whole tree is read in two processes (yq to turn every manifest into JSON,
# jq to make the record of them), not a few per file.
#
# Functions:
#   environment_content_data_rules     - the enrichment file as JSON
#   environment_content_data_documents - every manifest in a tree as JSON
#   environment_content_data_units     - the units and their resources
#   environment_content_data_pack      - the units into part documents
#   environment_content_data_configmaps - the index and part ConfigMaps
#
# Requires log and log_error from the caller's lib/log.bash, and
# lib/resource-checksum.bash for environment_content_data_configmaps.
#
# Required tools: yq 4, jq, awk, find, sed.

# shellcheck disable=SC2034 # the constants and the part count are read by the caller
# shellcheck disable=SC2154 # ENVIRONMENT_CONTENT_DATA_RUN_* and _SCHEMA_VERSION are set by the caller

# The dir at the top of a run's tree that holds the record: the index, and
# each part beside it as <name>-<n>.yaml. The name is reserved.
ENVIRONMENT_CONTENT_DATA_DIRNAME="kaptain-environment-content-data"
ENVIRONMENT_CONTENT_DATA_FILENAME="kaptain-environment-content-data.yaml"
ENVIRONMENT_CONTENT_DATA_NAME="kaptain-environment-content-data"
ENVIRONMENT_CONTENT_DATA_ROLE="kaptain-environment-content-data"
ENVIRONMENT_CONTENT_DATA_PART_ROLE="kaptain-environment-content-data-part"
ENVIRONMENT_CONTENT_DATA_KEY="content-data.yaml"

# A ConfigMap's data may total 1,048,576 bytes, keys and values together. A
# part has the one key, so its document may be that less the key's length.
ENVIRONMENT_CONTENT_DATA_PART_MAX_BYTES_DEFAULT=$((1048576 - ${#ENVIRONMENT_CONTENT_DATA_KEY}))

# A deployer set carries this file to tell the deploy how to apply the set (see
# main/kubernetes-run-image-deploy-manifests). It is not content: the deploy
# takes it out before anything is applied, so it is never listed.
ENVIRONMENT_CONTENT_DATA_MARKER_FILENAME="run-environment-seed-and-compare-marker.yaml"

# The enrichment file as a JSON list of rules, for the jq that applies them.
# Fails on a line that is not three columns or names a field this does not
# know, so a mistake in the file cannot quietly record nothing.
#
# Usage: environment_content_data_rules <kinds-file> <out-json>
environment_content_data_rules() {
  local kinds_file="$1"
  local out_json="$2"
  local problems
  if ! problems=$(jq -R -n '
      [ inputs
        | select(test("^[ \t]*(#|$)") | not)
        | . as $line
        | [ splits("[ \t]+") | select(length > 0) ]
        | if length != 3 then error("not three columns: \($line)") else . end
        | (.[0] | if contains("/")
                  then { group: split("/")[0], kind: split("/")[1] }
                  else { group: "", kind: . } end) as $target
        | (.[1] | split(":")) as $field
        | if ($field[0] | IN("replicas", "minReplicas", "maxReplicas", "ttlSecondsAfterFinished",
                             "schedule", "suspend", "podSpec", "container", "scaleTarget",
                             "workloadRef", "creates")) | not
          then error("unknown field \($field[0]): \($line)") else . end
        | if ($field[0] | IN("container", "creates")) and (($field[1] // "") | length) == 0
          then error("\($field[0]) needs a name after a colon: \($line)") else . end
        | { group: $target.group, kind: $target.kind, field: $field[0],
            path: (.[2] | ltrimstr(".") | split(".")) }
          + ( if $field[0] == "creates" then
                ( $field[1] | if contains("/")
                              then { createsGroup: split("/")[0], createsKind: split("/")[1] }
                              else { createsGroup: null, createsKind: . } end )
              elif $field[0] == "container" then { name: $field[1] }
              else {} end ) ]
      ' "${kinds_file}" 2>&1 > "${out_json}"); then
    log_error "Content data kinds file ${kinds_file} is not usable:"
    log_error "  ${problems}"
    return 1
  fi
}

# kind, apiVersion and metadata.name of a manifest yq cannot parse, read from
# its lines. Only a Secret template is read this way: it still holds tokens by
# design, and a token in the wrong place is not valid YAML. Only a column-0
# kind: or apiVersion: and a two-space name: inside a column-0 metadata: block
# count, so nested fields are not picked up.
#
# Usage: environment_content_data_document_from_lines <file> <source-path>
environment_content_data_document_from_lines() {
  local file="$1"
  local source_path="$2"
  local fields
  fields=$(awk '
    function value(line) {
      sub(/^[^:]*:[ \t]*/, "", line)
      sub(/[ \t]+#.*$/, "", line)
      gsub(/^["\047]|["\047]$/, "", line)
      return line
    }
    /^kind:/ { kind = value($0) }
    /^apiVersion:/ { api_version = value($0) }
    /^[^ \t#]/ { in_metadata = ($0 ~ /^metadata:/) }
    in_metadata && /^  name:/ { name = value($0) }
    END { printf "%s\t%s\t%s\n", kind, api_version, name }
  ' "${file}")
  jq -n -c --arg path "${source_path}" --arg fields "${fields}" '
    ($fields | split("\t")) as $read
    | { sourcePath: $path,
        doc: { apiVersion: $read[1], kind: $read[0], metadata: { name: $read[2] } } }'
}

# Every manifest under <tree> as one JSON line each, {"sourcePath": <path in
# the tree>, "doc": <the manifest>}, in <work-dir>/documents.jsonl, and the
# paths that were read as a JSON list in <work-dir>/files.json.
#
# Marker files are left out wherever they are. A manifest that cannot be read
# fails this, with every such file named, unless it is a Secret template.
#
# Usage: environment_content_data_documents <tree> <work-dir>
environment_content_data_documents() {
  local tree="$1"
  local work_dir="$2"
  local to_json='{"sourcePath": filename, "doc": .}'

  # Absolute: the reads below run from inside the tree
  mkdir -p "${work_dir}"
  work_dir="$(cd "${work_dir}" && pwd)"
  local documents="${work_dir}/documents.jsonl"
  local plain_list="${work_dir}/files-plain.txt"
  local template_list="${work_dir}/files-template.txt"

  (cd "${tree}" && find . -type f -name '*.yaml' ! -name "${ENVIRONMENT_CONTENT_DATA_MARKER_FILENAME}" \
      | sed 's|^\./||' | LC_ALL=C sort) > "${work_dir}/files.txt"
  grep -v '\.template\.yaml$' "${work_dir}/files.txt" > "${plain_list}" || true
  grep '\.template\.yaml$' "${work_dir}/files.txt" > "${template_list}" || true
  jq -R -n '[inputs]' "${work_dir}/files.txt" > "${work_dir}/files.json"

  : > "${documents}"

  # Everything that is not a template, in as few yq runs as the argument limit
  # allows. One file that cannot be read fails its run, so on failure each is
  # tried by itself to name them all, with what yq said of each. That is not
  # only bad YAML: a value JSON cannot carry (.inf, a whole number too big for
  # 64 bits) cannot be read into the record either.
  if [[ -s "${plain_list}" ]]; then
    if ! (cd "${tree}" && tr '\n' '\0' < "${plain_list}" \
          | xargs -0 yq -o=json -I=0 "${to_json}") >> "${documents}" 2> "${work_dir}/yq-errors.txt"; then
      local unreadable=0 path reason
      while IFS= read -r path; do
        if ! reason=$(cd "${tree}" && yq -o=json -I=0 "${to_json}" "${path}" 2>&1 > /dev/null); then
          log_error "  ${path}: cannot be read: ${reason##*: }"
          unreadable=$((unreadable + 1))
        fi
      done < "${plain_list}"
      if [[ "${unreadable}" -eq 0 ]]; then
        # Each can be read alone, so it was the run itself that failed
        while IFS= read -r reason; do
          log_error "  ${reason}"
        done < "${work_dir}/yq-errors.txt"
        log_error "The manifests in the final set could not be read together, so there is no content data"
        return 1
      fi
      log_error "${unreadable} manifest(s) in the final set cannot be read, so the content data would not be complete"
      return 1
    fi
  fi

  # Secret templates one at a time: one that does not parse is read by its lines
  local path
  while IFS= read -r path; do
    [[ -z "${path}" ]] && continue
    if ! (cd "${tree}" && yq -o=json -I=0 "${to_json}" "${path}") >> "${documents}" 2> /dev/null; then
      environment_content_data_document_from_lines "${tree}/${path}" "${path}" >> "${documents}"
    fi
  done < "${template_list}"
}

# The jq that turns the documents into units. Its inputs are the document
# lines, slurped. Named arguments, each a one-element list from --slurpfile:
#   $rules     the enrichment rules (environment_content_data_rules)
#   $units     {"<top-level dir>": {"kind": ..., "version": ...}, ...}
#   $cluster   the cluster-scoped kinds, as a list of names
#   $expected  the paths that were read, so one with no document is noticed
# Output: {"children": [<unit>, ...], "problems": [<message>, ...]}
read -r -d '' ENVIRONMENT_CONTENT_DATA_UNITS_JQ << 'JQ' || true
def drop_nulls: with_entries(select(.value != null));

def text: if type == "string" and length > 0 then . else null end;

# A key of a map, and null of anything that is not one
def get($key): if type == "object" then .[$key] else null end;

def api_group: if type == "string" and contains("/") then split("/")[0] else null end;

def whole_number: if type == "number" and . == floor and . >= 0 then . else null end;

# Quantities are strings in the record however the manifest wrote them. A key
# with no value sets nothing.
def quantities:
  if type == "object" then
    with_entries(select(.value != null) | .value |= tostring)
    | if length > 0 then . else null end
  else null end;

def container_entry($name):
  { name: $name,
    image: (get("image") | text),
    requests: (get("resources") | get("requests") | quantities),
    limits: (get("resources") | get("limits") | quantities) }
  | drop_nulls;

def container_list:
  if type == "array" then
    [ .[] | select((get("name") | text) != null) | container_entry(.name) ]
    | if length > 0 then . else null end
  else null end;

# A reference to another resource. The group is only meant when the kind is
# stated: with no kind, the manifest left both to a default.
def reference:
  if (get("name") | text) != null then
    (get("kind") | text) as $kind
    | { kind: $kind,
        apiGroup: (if $kind != null then (get("apiVersion") | api_group) else null end),
        name: .name }
    | drop_nulls
  else null end;

def at($path): try getpath($path) catch null;

def enrichment($rules):
  . as $doc
  | reduce $rules[] as $rule ({};
      ($doc | at($rule.path)) as $found
      | if ($rule.field | IN("replicas", "minReplicas", "maxReplicas", "ttlSecondsAfterFinished")) then
          ( ($found | whole_number) as $number
            | if $number != null then .[$rule.field] = $number else . end )
        elif $rule.field == "schedule" then
          ( if ($found | text) != null then .schedule = $found else . end )
        elif $rule.field == "suspend" then
          ( if ($found | type) == "boolean" then .suspend = $found else . end )
        elif $rule.field == "podSpec" then
          ( if ($found | type) == "object" then
              ( ($found | get("initContainers") | container_list) as $init
                | ($found | get("containers") | container_list) as $main
                | (if $init != null then .initContainers = ((.initContainers // []) + $init) else . end)
                | (if $main != null then .containers = ((.containers // []) + $main) else . end) )
            else . end )
        elif $rule.field == "container" then
          ( if ($found | type) == "object"
            then .containers = ((.containers // []) + [ $found | container_entry($rule.name) ])
            else . end )
        elif $rule.field == "scaleTarget" then
          ( ($found | reference) as $reference
            | if $reference != null then .scaleTarget = $reference else . end )
        elif $rule.field == "workloadRef" then
          ( ($found | reference) as $reference
            | if $reference != null and $reference.kind != null then .workloadRef = $reference else . end )
        elif $rule.field == "creates" then
          ( if ($found | text) != null then
              .creates = ((.creates // [])
                          + [ { kind: $rule.createsKind, apiGroup: $rule.createsGroup, name: $found } | drop_nulls ])
            else . end )
        else . end)
  | { replicas, minReplicas, maxReplicas, schedule, suspend, ttlSecondsAfterFinished,
      initContainers, containers, scaleTarget, workloadRef, creates }
  | drop_nulls;

def resource_entry($rules; $cluster):
  .sourcePath as $path
  | .doc as $doc
  | ($doc | get("apiVersion") | api_group) as $group
  | ( { kind: $doc.kind,
        apiGroup: $group,
        name: $doc.metadata.name,
        clusterScoped: (if any($cluster[]; . == $doc.kind) then true else null end),
        sourcePath: $path }
      | drop_nulls )
    + ( $doc | enrichment([ $rules[] | select(.kind == $doc.kind and .group == ($group // "")) ]) );

def problem:
  if (.doc | type) != "object" then "\(.sourcePath): is not a manifest (it must be one YAML map)"
  elif (.doc | get("kind") | text) == null then "\(.sourcePath): has no kind"
  elif (.doc | get("metadata") | get("name") | text) == null then "\(.sourcePath): has no metadata.name"
  else null end;

def in_order: sort_by([.sourcePath, .kind, .name]);

. as $all
| $units[0] as $top_units
| [ $all[] | select(problem == null) ] as $good
| ( [ $all[] | problem | select(. != null) ]
    + [ ($expected[0] - [ $all[].sourcePath ])[] | "\(.): holds no document" ] ) as $problems

# A product's units: the second-level dirs that carry lineage data, which says
# what kind each is. Its version is the one the build that made it labelled its
# lineage ConfigMap with.
| ( [ $good[]
      | (.sourcePath | split("/")) as $segments
      | select(($segments | length) == 3 and $top_units[$segments[0]].kind == "product")
      | ($segments[2] | capture("^kaptain-(?<kind>app|bundle)-lineage-data\\.yaml$")) as $lineage
      | { key: "\($segments[0])/\($segments[1])",
          value: { kind: $lineage.kind,
                   version: (.doc | get("metadata") | get("labels") | get("kaptain.org/version")
                             | if type == "number" then tostring else text end) } } ]
    | from_entries ) as $product_units

| [ $good[]
    | (.sourcePath | split("/")) as $segments
    | resource_entry($rules[0]; $cluster[0]) as $entry
    | if ($segments | length) == 1 then
        { unit: .sourcePath, standalone: true, entry: $entry }
      else
        $segments[0] as $top
        | { unit: $top,
            child: ( if ($segments | length) >= 3 and $product_units["\($top)/\($segments[1])"] != null
                     then $segments[1] else null end ),
            entry: $entry }
      end ] as $placed

| { children:
      [ $placed | group_by(.unit)[]
        | .[0].unit as $name
        | if .[0].standalone == true then
            { name: $name, kind: "standalone", resources: (map(.entry) | in_order) }
          else
            ($top_units[$name] // { kind: "set" }) as $unit
            | (map(select(.child == null) | .entry) | in_order) as $own
            | [ map(select(.child != null)) | group_by(.child)[]
                | .[0].child as $child
                | $product_units["\($name)/\($child)"] as $described
                | { name: $child, kind: $described.kind, version: $described.version,
                    resources: (map(.entry) | in_order) }
                | drop_nulls ] as $children
            | ( { name: $name, kind: $unit.kind, version: ($unit.version | text) } | drop_nulls )
              + ( if $unit.kind == "product" then
                    (if ($own | length) > 0 then { resources: $own } else {} end)
                    + (if ($children | length) > 0 then { children: $children } else {} end)
                  else { resources: $own } end )
          end ],
    problems: $problems }
JQ

# The units of a run and every resource in each, from its documents.
# Fails, with each one named, on a manifest that has no kind or no name.
#
# Usage: environment_content_data_units <work-dir> <rules-json> <units-json>
#          <cluster-kinds-file> <out-json>
#   <work-dir>            holds documents.jsonl and files.json
#   <units-json>          {"<top-level dir>": {"kind": ..., "version": ...}}
#   <cluster-kinds-file>  one cluster-scoped kind per line
environment_content_data_units() {
  local work_dir="$1"
  local rules_json="$2"
  local units_json="$3"
  local cluster_kinds_file="$4"
  local out_json="$5"

  awk 'NF && $1 !~ /^#/ { gsub(/^[ \t]+|[ \t]+$/, "", $0); print }' "${cluster_kinds_file}" \
    | jq -R -n '[inputs]' > "${work_dir}/cluster-kinds.json"

  jq -s \
    --slurpfile rules "${rules_json}" \
    --slurpfile units "${units_json}" \
    --slurpfile cluster "${work_dir}/cluster-kinds.json" \
    --slurpfile expected "${work_dir}/files.json" \
    "${ENVIRONMENT_CONTENT_DATA_UNITS_JQ}" "${work_dir}/documents.jsonl" > "${out_json}" || return 1

  local problem_count
  problem_count=$(jq '.problems | length' "${out_json}")
  if [[ "${problem_count}" -gt 0 ]]; then
    local problem
    while IFS= read -r problem; do
      log_error "  ${problem}"
    done < <(jq -r '.problems[]' "${out_json}")
    log_error "${problem_count} file(s) in the final set are not resources the content data can list"
    return 1
  fi
}

# Pack the units into part documents, whole units only, in name order. A unit
# is added to the part in hand and the part measured: when it would go over
# <max-bytes> the part is closed as it stood and the unit starts the next one.
# What is measured is the document as the ConfigMap will hold it.
#
# Writes <out-prefix>1.yaml, <out-prefix>2.yaml, ... and sets
# ENVIRONMENT_CONTENT_DATA_PART_COUNT. Fails when one unit alone is too big.
#
# Usage: environment_content_data_pack <units-json> <part-api-version>
#          <max-bytes> <out-prefix>
environment_content_data_pack() {
  local units_json="$1"
  local api_version="$2"
  local max_bytes="$3"
  local out_prefix="$4"

  rm -f "${out_prefix:?}"[0-9]*.yaml
  ENVIRONMENT_CONTENT_DATA_PART_COUNT=0

  # The units as one YAML list: a line starting '- ' at the left margin begins
  # a unit, and nothing inside a unit can start there.
  local count
  count=$(yq -P -o=yaml '.children' "${units_json}" | LC_ALL=C awk \
      -v api_version="${api_version}" -v max_bytes="${max_bytes}" -v out_prefix="${out_prefix}" '
    function close_unit() {
      if (unit == "") return
      if (part == 0 || size + unit_size > max_bytes) {
        if (part > 0) close(file)
        part++
        file = out_prefix part ".yaml"
        header = "apiVersion: " api_version "\npart: " part "\nchildren:\n"
        printf "%s", header > file
        size = length(header)
        if (size + unit_size > max_bytes) {
          too_big = unit_name
          too_big_size = size + unit_size
        }
      }
      printf "%s", unit > file
      size += unit_size
      unit = ""
      unit_size = 0
    }
    /^- / {
      close_unit()
      unit_name = $0
      sub(/^- name: /, "", unit_name)
    }
    {
      unit = unit "  " $0 "\n"
      unit_size += length($0) + 3
    }
    END {
      close_unit()
      if (too_big != "") {
        printf "%s\t%d\n", too_big, too_big_size > "/dev/stderr"
        exit 3
      }
      print part
    }
  ' 2> "${out_prefix}too-big.txt") || {
    local too_big
    too_big=$(cat "${out_prefix}too-big.txt")
    if [[ "${too_big}" == *"	"* ]]; then
      log_error "The unit '${too_big%%	*}' alone needs ${too_big##*	} bytes of content data, more than the ${max_bytes} one part can hold"
    else
      log_error "The content data units could not be packed into parts: ${too_big}"
    fi
    return 1
  }
  rm -f "${out_prefix:?}too-big.txt"
  ENVIRONMENT_CONTENT_DATA_PART_COUNT="${count}"
}

# A ConfigMap around a document, on stdout. Built by hand, not through a token
# generator: every name is concrete by now.
#
# Usage: environment_content_data_configmap <document-file> <name> <namespace>
#          <immutable: true|false> <label>...
environment_content_data_configmap() {
  local document_file="$1"
  local name="$2"
  local namespace="$3"
  local immutable="$4"
  shift 4

  printf 'apiVersion: v1\n'
  printf 'kind: ConfigMap\n'
  printf 'metadata:\n'
  printf '  name: %s\n' "${name}"
  printf '  namespace: %s\n' "${namespace}"
  printf '  labels:\n'
  local label
  for label in "$@"; do
    printf '    %s: "%s"\n' "${label%%=*}" "${label#*=}"
  done
  if [[ "${immutable}" == "true" ]]; then
    printf 'immutable: true\n'
  fi
  printf 'data:\n'
  printf '  %s: |\n' "${ENVIRONMENT_CONTENT_DATA_KEY}"
  sed 's/^/    /' "${document_file}"
}

# Write the index and the part ConfigMaps into the record's dir in <tree>, the
# parts named by checksum.
#
# The parts are written under the standard checksum marker and named by the
# standard pass, which also puts the names it gives them into the index. That
# runs over these files alone: nothing else refers to a part, and every other
# marked name in the tree was settled before the tree was read.
#
# With <name the parts> false the pass is not run: the parts and the index's
# list of them keep the markers, for the deploy to name.
#
# Configuration (set by the caller):
#   ENVIRONMENT_CONTENT_DATA_RUN_KIND     environment | run-platform
#   ENVIRONMENT_CONTENT_DATA_RUN_NAME     the run's name, and its namespace
#   ENVIRONMENT_CONTENT_DATA_RUN_VERSION  the run's version
#   ENVIRONMENT_CONTENT_DATA_SCHEMA_VERSION  the schema version the documents
#                                            declare
#
# Usage: environment_content_data_configmaps <tree> <part-prefix> <part-count>
#          <staging-dir> <checksum-order-file> <name the parts: true|false>
#   <part-prefix>  as given to environment_content_data_pack
environment_content_data_configmaps() {
  local tree="$1"
  local part_prefix="$2"
  local part_count="$3"
  local staging_dir="$4"
  local order_file="$5"
  local name_parts="$6"

  rm -rf "${staging_dir:?}"
  mkdir -p "${staging_dir}"

  local run_labels=(
    "kaptain.org/run-kind=${ENVIRONMENT_CONTENT_DATA_RUN_KIND}"
    "kaptain.org/run-name=${ENVIRONMENT_CONTENT_DATA_RUN_NAME}"
  )

  # The index: which run this is and the names of its parts, and nothing more.
  # The version is quoted: 1.1 unquoted is a number.
  local index_document="${staging_dir}/index-document"
  {
    printf 'apiVersion: kaptain.org/environment-content-data-index/%s\n' "${ENVIRONMENT_CONTENT_DATA_SCHEMA_VERSION}"
    printf 'kind: %s\n' "${ENVIRONMENT_CONTENT_DATA_RUN_KIND}"
    printf 'name: %s\n' "${ENVIRONMENT_CONTENT_DATA_RUN_NAME}"
    printf 'version: "%s"\n' "${ENVIRONMENT_CONTENT_DATA_RUN_VERSION}"
    printf 'parts:\n'
    local number
    for ((number = 1; number <= part_count; number++)); do
      printf '  - %s-%d-configmap-checksum\n' "${ENVIRONMENT_CONTENT_DATA_NAME}" "${number}"
    done
  } > "${index_document}"
  environment_content_data_configmap "${index_document}" "${ENVIRONMENT_CONTENT_DATA_NAME}" \
    "${ENVIRONMENT_CONTENT_DATA_RUN_NAME}" false \
    "kaptain.org/role=${ENVIRONMENT_CONTENT_DATA_ROLE}" \
    "${run_labels[@]}" \
    "kaptain.org/run-version=${ENVIRONMENT_CONTENT_DATA_RUN_VERSION}" \
    > "${staging_dir}/${ENVIRONMENT_CONTENT_DATA_FILENAME}"
  rm -f "${index_document:?}"

  # The parts: immutable, and with nothing on them that changes per release
  for ((number = 1; number <= part_count; number++)); do
    environment_content_data_configmap "${part_prefix}${number}.yaml" \
      "${ENVIRONMENT_CONTENT_DATA_NAME}-${number}-configmap-checksum" \
      "${ENVIRONMENT_CONTENT_DATA_RUN_NAME}" true \
      "kaptain.org/role=${ENVIRONMENT_CONTENT_DATA_PART_ROLE}" \
      "${run_labels[@]}" \
      > "${staging_dir}/${ENVIRONMENT_CONTENT_DATA_NAME}-${number}.yaml"
  done

  # Fails by itself if a part is left unnamed, as with an order file that has
  # no ConfigMap in it
  if [[ "${name_parts}" == "true" ]]; then
    checksum_tree "${staging_dir}" "${order_file}" || return 1
  fi

  mkdir -p "${tree}/${ENVIRONMENT_CONTENT_DATA_DIRNAME}"
  cp "${staging_dir}"/*.yaml "${tree}/${ENVIRONMENT_CONTENT_DATA_DIRNAME}/"
}
