#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)

bats_require_minimum_version 1.5.0

load helpers

SCRIPT="$SCRIPTS_DIR/load-final-kaptainpm-yaml"

setup() {
  local base_dir
  base_dir=$(create_test_dir "load-final-kaptainpm-yaml")
  export TEST_DIR="${base_dir}"

  # Script expects kaptainpm/final/KaptainPM.yaml relative to cwd
  mkdir -p "${TEST_DIR}/kaptainpm/final"

  # Capture outputs via GITHUB_OUTPUT
  export GITHUB_OUTPUT="${TEST_DIR}/github-output"
  touch "${GITHUB_OUTPUT}"

  export BUILD_KIND="test-build"
  # Always present in reality: validate-tooling runs first and sets it
  export IMAGE_BUILD_COMMAND="docker"
  unset REFERENCE_SCRIPT_OUTPUT 2>/dev/null || true

  # Platform registry/namespace defaults - always present in reality (GH:
  # registry-defaults step, local: detect-build-context). Individual tests
  # unset these to exercise the no-default platform paths.
  export DOCKER_TARGET_REGISTRY="ghcr.io"
  export DOCKER_TARGET_NAMESPACE="kube-kaptain"
}

# Write a minimal valid KaptainPM.yaml with the given kind
write_pm() {
  local kind="${1:-test-build}"
  cat > "${TEST_DIR}/kaptainpm/final/KaptainPM.yaml" << EOF
apiVersion: kaptain.org/1.10
kind: ${kind}
EOF
}

run_script() {
  run bash -c "cd '${TEST_DIR}' && GITHUB_OUTPUT='${GITHUB_OUTPUT}' '${SCRIPT}'"
}

# Read a value from GITHUB_OUTPUT
github_output_value() {
  grep "^${1}=" "${GITHUB_OUTPUT}" | tail -1 | cut -d= -f2-
}

# Assert a value in GITHUB_OUTPUT
assert_github_output() {
  local name="${1}"
  local expected="${2}"
  local actual
  actual=$(github_output_value "${name}")
  if [[ "${actual}" != "${expected}" ]]; then
    echo "Expected ${name}=${expected}"
    echo "Actual ${name}=${actual}"
    return 1
  fi
}

# =============================================================================
# Kind validation
# =============================================================================

@test "fails when BUILD_KIND not set" {
  write_pm
  unset BUILD_KIND
  run_script
  [ "${status}" -ne 0 ]
  assert_output_contains "BUILD_KIND is required"
}

@test "fails when KaptainPM.yaml is missing" {
  rm -rf "${TEST_DIR}/kaptainpm"
  run_script
  [ "${status}" -ne 0 ]
  assert_output_contains "Project manifest not found"
}

@test "fails when kind is missing from yaml" {
  cat > "${TEST_DIR}/kaptainpm/final/KaptainPM.yaml" << 'EOF'
apiVersion: kaptain.org/1.10
EOF
  run_script
  [ "${status}" -ne 0 ]
  assert_output_contains "does not declare a kind"
}

@test "fails when kind does not match BUILD_KIND" {
  write_pm "wrong-kind"
  run_script
  [ "${status}" -ne 0 ]
  assert_output_contains "Kind mismatch"
}

# =============================================================================
# The minimal file
# =============================================================================

# A file with only its kind, in the stock environment, is one input. Every
# check that needs nothing more shares this one run: a run costs seconds, and
# the same input gives the same output however many times it is asked.
@test "minimal file: kind is checked, defaults apply, nothing optional is exported" {
  write_pm "test-build"
  unset RELEASE_BRANCH 2>/dev/null || true
  run_script
  [ "${status}" -eq 0 ]

  # The file sets nothing, so nothing is counted as loaded from it
  assert_output_contains "Loaded 0 value(s) from KaptainPM.yaml"

  # The kind matches BUILD_KIND and is published
  assert_output_contains "Kind matched: test-build"
  assert_github_output "BUILD_KIND" "test-build"

  # Defaults for fields the file does not set
  assert_github_output "OUTPUT_SUB_PATH" "kaptain-out"
  assert_github_output "GITHUB_RELEASE_ENABLED" "true"
  assert_github_output "CHANGE_SOURCE_NOTE_ENABLED" "true"
  assert_github_output "KUBERNETES_WORKLOAD_TYPE" "deployment"
  assert_github_output "KUBERNETES_CONFIGMAP_SUB_PATH" "src/configmap"
  assert_github_output "KUBERNETES_SECRET_TEMPLATE_SUB_PATH" "src/secret.template"

  # No incoming RELEASE_BRANCH and no file config: main
  assert_github_output "RELEASE_BRANCH" "main"

  # Registry and namespace: the platform defaults are used, and always emitted
  assert_github_output "DOCKER_TARGET_REGISTRY" "ghcr.io"
  assert_github_output "DOCKER_TARGET_NAMESPACE" "kube-kaptain"

  # DOCKER_REGISTRY_LOGINS is not exported when absent
  assert_output_not_contains "DOCKER_REGISTRY_LOGINS"

  # No pending builtin tokens file is a silent no-op
  [ ! -d "${TEST_DIR}/kaptain-out/builtin-resolved-tokens" ]
}

# =============================================================================
# Incoming environment against the file
# =============================================================================

# The fallbacks come from the defaults files, which are env overridable by
# design, so a wrapper supplied value is honoured when the yaml is silent - but
# never over an explicit yaml value.
@test "incoming env is honoured when yaml absent: OUTPUT_SUB_PATH and GITHUB_RELEASE_ENABLED" {
  write_pm
  export OUTPUT_SUB_PATH="wrapper-out"
  export GITHUB_RELEASE_ENABLED="false"
  run_script
  [ "${status}" -eq 0 ]
  assert_github_output "OUTPUT_SUB_PATH" "wrapper-out"
  assert_github_output "GITHUB_RELEASE_ENABLED" "false"
}

@test "OUTPUT_SUB_PATH from yaml wins over incoming env" {
  cat > "${TEST_DIR}/kaptainpm/final/KaptainPM.yaml" << 'EOF'
apiVersion: kaptain.org/1.10
kind: test-build
spec:
  global:
    outputSubPath: custom-out
EOF
  export OUTPUT_SUB_PATH="wrapper-out"
  run_script
  [ "${status}" -eq 0 ]
  assert_github_output "OUTPUT_SUB_PATH" "custom-out"
}

# =============================================================================
# Fields set in the file
# =============================================================================

# One file that sets many unrelated fields, each read back from its export.
# The fields do not affect one another, so one run answers for all of them.
# Where a field takes more than one form, this file has the string form and
# the next test has the bare one.
@test "fields in the file: each is exported under its name (string forms)" {
  cat > "${TEST_DIR}/kaptainpm/final/KaptainPM.yaml" << 'EOF'
apiVersion: kaptain.org/1.10
kind: test-build
spec:
  global:
    release:
      branch: trunk
      additionalBranches: main-1.34
    tokens:
      delimiterStyle: "@@"
  platform:
    githubActions:
      release:
        enabled: "false"
        rawFiles: dist/notes-VERSION.md,dist/sums-VERSION.txt
  main:
    changeSource:
      noteEnabled: "false"
    docker:
      platform: linux/amd64,linux/arm64
      targetRegistry: quay.io
      targetNamespace: my-ns
      logins:
        - registry: ghcr.io
          username: user
    layer:
      tokenSubstitution: "false"
      packagingBaseImage: alpine:3.19
    environment:
      imagePullSecrets: DISABLED
      deployMode: job
      jobPostDeploySleepAfterSuccess: 5m
      jobPostDeploySleepAfterFailure: 2d
      namespace:
        additionalLabels: 'tier=platform'
        additionalAnnotations: 'owner=platform-team'
    generators:
      workload:
        type: statefulset
      namespace:
        enabled: true
        name: '${Environment}'
        combinedSubPath: extra
        additionalLabels: 'tier=tools'
        additionalAnnotations: 'owner=platform-team'
    vendorHelmRendered:
      moveFiles:
        - from: a.yaml
          to: b.yaml
      sedReplace:
        - pattern: foo
          replacement: bar
          file: test.yaml
      yqTransform:
        - expression: ".foo = \"bar\""
          file: test.yaml
      imageRetags:
        - sourceImage: foo:1.0
          targetImage: bar:1.0
EOF
  unset RELEASE_BRANCH 2>/dev/null || true
  run_script
  [ "${status}" -eq 0 ]

  # The count the script logs for this file. It is pinned so a change to how
  # the fields are read cannot quietly count them differently.
  assert_output_contains "Loaded 24 value(s) from KaptainPM.yaml"

  # String forms of the two release and change source switches
  assert_github_output "GITHUB_RELEASE_ENABLED" "false"
  assert_github_output "CHANGE_SOURCE_NOTE_ENABLED" "false"

  # Mapping loop: a spot check of fields from different parts of the file
  assert_github_output "TOKEN_DELIMITER_STYLE" "@@"
  assert_github_output "GITHUB_RELEASE_RAW_FILES" "dist/notes-VERSION.md,dist/sums-VERSION.txt"
  assert_github_output "DOCKER_PLATFORM" "linux/amd64,linux/arm64"
  assert_github_output "LAYER_TOKEN_SUBSTITUTION" "false"
  assert_github_output "LAYER_PACKAGING_BASE_IMAGE" "alpine:3.19"
  assert_github_output "KUBERNETES_WORKLOAD_TYPE" "statefulset"

  # spec.main.environment
  assert_github_output "ENV_IMAGE_PULL_SECRETS" "DISABLED"
  assert_github_output "ENV_JOB_POST_DEPLOY_SLEEP_AFTER_SUCCESS" "5m"
  assert_github_output "ENV_JOB_POST_DEPLOY_SLEEP_AFTER_FAILURE" "2d"
  assert_github_output "ENV_NAMESPACE_ADDITIONAL_LABELS" "tier=platform"
  assert_github_output "ENV_NAMESPACE_ADDITIONAL_ANNOTATIONS" "owner=platform-team"

  # spec.main.generators.namespace, the name kept as written
  assert_github_output "KUBERNETES_NAMESPACE_GENERATION_ENABLED" "true"
  assert_github_output "KUBERNETES_NAMESPACE_NAME" '${Environment}'
  assert_github_output "KUBERNETES_NAMESPACE_COMBINED_SUB_PATH" "extra"
  assert_github_output "KUBERNETES_NAMESPACE_ADDITIONAL_LABELS" "tier=tools"
  assert_github_output "KUBERNETES_NAMESPACE_ADDITIONAL_ANNOTATIONS" "owner=platform-team"

  # Registry and namespace: spec values win over the platform defaults
  assert_github_output "DOCKER_TARGET_REGISTRY" "quay.io"
  assert_github_output "DOCKER_TARGET_NAMESPACE" "my-ns"

  # No incoming RELEASE_BRANCH: the file config applies, additional branches too
  assert_github_output "RELEASE_BRANCH" "trunk"
  assert_github_output "ADDITIONAL_RELEASE_BRANCHES" "main-1.34"

  # Lists are exported as JSON
  assert_output_contains "DOCKER_REGISTRY_LOGINS"
  local value
  value=$(github_output_value "DOCKER_REGISTRY_LOGINS")
  [[ -n "${value}" ]] || return 1
  [[ "${value}" == *"ghcr.io"* ]] || return 1
  value=$(github_output_value "VENDOR_HELM_RENDERED_MOVE_FILES")
  [[ -n "${value}" ]] || return 1
  [[ "${value}" == *"a.yaml"* ]] || return 1
  value=$(github_output_value "VENDOR_HELM_RENDERED_SED_REPLACE")
  [[ -n "${value}" ]] || return 1
  [[ "${value}" == *"foo"* ]] || return 1
  value=$(github_output_value "VENDOR_HELM_RENDERED_YQ_TRANSFORM")
  [[ -n "${value}" ]] || return 1
  value=$(github_output_value "VENDOR_HELM_RENDERED_IMAGE_RETAGS")
  [[ -n "${value}" ]] || return 1
  [[ "${value}" == *"foo:1.0"* ]] || return 1
}

# Bare YAML booleans and numbers, where the file above has strings.
#
# The two switches are read via kaptainpm_bool, not yq's // operator, so an
# explicit bare boolean false survives instead of being clobbered by the
# default. Booleans read through the generic field mappings are lowercased, so
# an uppercase YAML boolean reaches the generators as true/false.
@test "fields in the file: bare booleans and numbers keep their value (bare forms)" {
  cat > "${TEST_DIR}/kaptainpm/final/KaptainPM.yaml" << 'EOF'
apiVersion: kaptain.org/1.10
kind: test-build
spec:
  platform:
    githubActions:
      release:
        enabled: false
  main:
    changeSource:
      noteEnabled: false
    docker:
      targetIncludeNamespace: false
    layer:
      tokenSubstitution: false
    environment:
      deployMode: job
      jobPostDeploySleepAfterSuccess: 600
      autoGenerateImagePullSecrets: false
    generators:
      service:
        enabled: TRUE
EOF
  run_script
  [ "${status}" -eq 0 ]

  assert_output_contains "Loaded 7 value(s) from KaptainPM.yaml"

  # Bare boolean false is preserved
  assert_github_output "GITHUB_RELEASE_ENABLED" "false"
  assert_github_output "CHANGE_SOURCE_NOTE_ENABLED" "false"
  assert_github_output "LAYER_TOKEN_SUBSTITUTION" "false"
  assert_github_output "ENV_AUTO_GENERATE_IMAGE_PULL_SECRETS" "false"

  # An uppercase YAML boolean is exported lowercase
  assert_github_output "KUBERNETES_SERVICE_GENERATION_ENABLED" "true"

  # Bare integer seconds
  assert_github_output "ENV_JOB_POST_DEPLOY_SLEEP_AFTER_SUCCESS" "600"

  # targetIncludeNamespace=false: namespace emitted empty despite platform default
  assert_github_output "DOCKER_TARGET_NAMESPACE" ""
  [[ "$output" == *"targetIncludeNamespace=false"* ]] || return 1
}

# =============================================================================
# The mapping table
#
# Most fields reach their variable through one table of <yaml path>:<VARIABLE>
# pairs in the script. These tests hold whatever reads that table to three
# things: every pair is honoured, a value never lands under a neighbour's name
# whichever fields are set or missing, and a value is exported exactly as
# written. They take the table from the script, so a new pair is covered the
# day it is added.
# =============================================================================

# The table, one "<yaml path> <VARIABLE>" per line, in the script's order
mapped_fields() {
  awk '/^MAPPINGS=\(/ { inside = 1; next } inside && /^\)/ { inside = 0 } inside' "${SCRIPT}" \
    | sed -n -E 's/^[[:space:]]*"([^":]+):([^"]+)".*$/\1 \2/p'
}

# Write a file that sets mapped fields, each to a value that says which field
# it is (value-<position in the table>), and note what must follow from it.
# Usage: write_pm_mapped_fields <all|odd|even>
# Sets MAPPED_EXPORTS and MAPPED_LOG_LINES to files of the expected lines, and
# MAPPED_PLATFORM_SET to true when docker.platform is among the fields set.
write_pm_mapped_fields() {
  local which="${1}" position=0 path name value
  local expression='.apiVersion = "kaptain.org/1.10" | .kind = "test-build"'
  MAPPED_EXPORTS="${TEST_DIR}/mapped-exports-expected"
  MAPPED_LOG_LINES="${TEST_DIR}/mapped-log-lines-expected"
  MAPPED_PLATFORM_SET="false"
  : > "${MAPPED_EXPORTS}"
  : > "${MAPPED_LOG_LINES}"
  while read -r path name; do
    position=$((position + 1))
    if [[ "${which}" == "odd" && $((position % 2)) -eq 0 ]]; then continue; fi
    if [[ "${which}" == "even" && $((position % 2)) -eq 1 ]]; then continue; fi
    value="value-${position}"
    # The one mapped field whose value the script checks: it must be a real
    # platform, so it is asserted by name instead of by its position
    if [[ "${path}" == "spec.main.docker.platform" ]]; then
      expression="${expression} | .${path} = \"linux/amd64\""
      MAPPED_PLATFORM_SET="true"
      continue
    fi
    expression="${expression} | .${path} = \"${value}\""
    echo "${name}=${value}" >> "${MAPPED_EXPORTS}"
    echo "Field .${path} = \"${value}\" exported as ${name}" >> "${MAPPED_LOG_LINES}"
  done < <(mapped_fields)
  if [[ "${position}" -lt 200 ]]; then
    echo "Only ${position} mappings were read from ${SCRIPT}: has the table moved?"
    return 1
  fi
  yq -n "${expression}" > "${TEST_DIR}/kaptainpm/final/KaptainPM.yaml"
}

# Every value-<n> in a file of NAME=value lines must be an expected one under
# its expected name, and every expected one must be there. A stray, a missing
# one and one under the wrong name all show up in the difference.
# Usage: assert_mapped_exports <file>
assert_mapped_exports() {
  local actual="${TEST_DIR}/mapped-exports-actual"
  grep -E '^[A-Z0-9_]+=value-[0-9]+$' "${1}" | sort -u > "${actual}" || true
  if ! diff <(sort "${MAPPED_EXPORTS}") "${actual}"; then
    echo "Mapped exports in ${1} differ (< expected, > actual)"
    return 1
  fi
}

# GITHUB_OUTPUT, all of it, must be what a file that sets nothing gives, with
# the fields that were set laid over it: no line more, none fewer, none changed.
# Usage: assert_exports_are_nothing_set_plus_mapped <exports-of-nothing-set>
assert_exports_are_nothing_set_plus_mapped() {
  local expected="${TEST_DIR}/all-exports-expected" actual="${TEST_DIR}/all-exports-actual"
  local laid_over="${TEST_DIR}/mapped-exports-laid-over"
  cp "${MAPPED_EXPORTS}" "${laid_over}"
  if [[ "${MAPPED_PLATFORM_SET}" == "true" ]]; then
    echo "DOCKER_PLATFORM=linux/amd64" >> "${laid_over}"
  fi
  {
    awk -F= 'NR == FNR { set[$1] = 1; next } !($1 in set)' "${laid_over}" "${1}"
    cat "${laid_over}"
  } | sort -u > "${expected}"
  sort -u "${GITHUB_OUTPUT}" > "${actual}"
  if ! diff "${expected}" "${actual}"; then
    echo "GITHUB_OUTPUT differs from nothing set plus the mapped fields (< expected, > actual)"
    return 1
  fi
}

# The same for the log: one line per field set, naming its path, and no other
assert_mapped_log_lines() {
  local actual="${TEST_DIR}/mapped-log-lines-actual"
  echo "${output}" | grep -E '^Field \.[^ ]+ = "value-[0-9]+" exported as [A-Z0-9_]+$' | sort -u > "${actual}" || true
  if ! diff <(sort "${MAPPED_LOG_LINES}") "${actual}"; then
    echo "Mapped log lines differ (< expected, > actual)"
    return 1
  fi
}

# Usage: assert_github_output_line <the whole line, exactly>
assert_github_output_line() {
  if ! grep -qxF -- "${1}" "${GITHUB_OUTPUT}"; then
    echo "No such line in GITHUB_OUTPUT: ${1}"
    return 1
  fi
}

# Usage: assert_not_exported <VARIABLE>
assert_not_exported() {
  local count
  count=$(grep -c "^${1}=" "${GITHUB_OUTPUT}" || true)
  if [[ "${count}" -ne 0 ]]; then
    echo "${1} was exported: $(grep "^${1}=" "${GITHUB_OUTPUT}")"
    return 1
  fi
}

# Four runs: nothing set, to know what the script exports regardless, then the
# whole table at once, then each half of it with the other half missing. The
# halves put every field between two neighbours in the other state, both ways
# round.
@test "mapping table: all of it, then each half, every field is exported under its own name and nothing else changes" {
  # The reference flow reads the same values from its own file
  export REFERENCE_SCRIPT_OUTPUT="${TEST_DIR}/reference-script-output"

  write_pm
  run_script
  [[ "${status}" -eq 0 ]] || { echo "${output}"; return 1; }
  sort -u "${GITHUB_OUTPUT}" > "${TEST_DIR}/exports-of-nothing-set"

  local which
  for which in all odd even; do
    echo "With ${which} of the mapped fields set:"
    write_pm_mapped_fields "${which}" || return 1
    : > "${GITHUB_OUTPUT}"
    : > "${REFERENCE_SCRIPT_OUTPUT}"
    run_script
    [[ "${status}" -eq 0 ]] || { echo "${output}"; return 1; }
    assert_exports_are_nothing_set_plus_mapped "${TEST_DIR}/exports-of-nothing-set" || return 1
    assert_mapped_exports "${REFERENCE_SCRIPT_OUTPUT}" || return 1
    assert_mapped_log_lines || return 1
  done
}

# What the script does today with values that are awkward to carry, pinned so
# that a change to how the table is read cannot alter any of it unnoticed. Not
# all of it is by design: the checks that are not say so.
@test "mapping table: awkward values are exported exactly as written, and empty ones are skipped" {
  cat > "${TEST_DIR}/kaptainpm/final/KaptainPM.yaml" << 'EOF'
apiVersion: kaptain.org/1.10
kind: test-build
metadata:
  description: |-
    first line
    second line
spec:
  global:
    configSubPath: "two words"
    secretsSubPath: "  padded  "
    tokens:
      nameValidation: "null"
      substitutionPasses: 42
      valueTrailingNewline: TRUE
    release:
      versioning:
        maxParts: -3
        strategy: "017"
        patternType: "true"
        useSourceVersionExact: False
        source:
          subPath: ""
          fileName: ~
          pattern: {}
          prefixParts: []
        sourceTwo:
          subPath: "{}"
          fileName: "[]"
          pattern: 0
          prefixParts: null
  main:
    hooks:
      preBuild: 'a=b,c=d'
      preTaggingTests: 'http://x/y#frag: yes'
      postVersionsAndNaming: 'it''s "quoted"'
      preDockerPrepare: 'back\slash and \n stays'
      postDockerTests: '$(touch pwned) `touch pwned2` ${HOME}'
      prePackagePrepare: '*.yaml ? [a-z]'
      postPackageTests: "tab\there"
      prePublish: 'naïve ✓'
      postBuild: '-n -e looks like echo flags'
    manifests:
      subPath: 'after the awkward ones'
EOF
  run_script
  [[ "${status}" -eq 0 ]] || { echo "${output}"; return 1; }
  assert_output_contains "Loaded 21 value(s) from KaptainPM.yaml" || return 1

  # Spaces inside a value, and at either end of it
  assert_github_output_line 'CONFIG_SUB_PATH=two words' || return 1
  assert_github_output_line 'SECRETS_SUB_PATH=  padded  ' || return 1

  # Numbers and booleans, bare and quoted: booleans always lowercase
  assert_github_output_line 'TOKEN_SUBSTITUTION_PASSES=42' || return 1
  assert_github_output_line 'TAG_VERSION_MAX_PARTS=-3' || return 1
  assert_github_output_line 'TAG_VERSION_SOURCE_TWO_PATTERN=0' || return 1
  assert_github_output_line 'TAG_VERSION_CALCULATION_STRATEGY=017' || return 1
  assert_github_output_line 'CONFIG_VALUE_TRAILING_NEWLINE=true' || return 1
  assert_github_output_line 'TAG_VERSION_USE_SOURCE_VERSION_EXACT=false' || return 1
  assert_github_output_line 'TAG_VERSION_PATTERN_TYPE=true' || return 1

  # Characters that mean something to a shell, to YAML or to echo
  assert_github_output_line 'HOOK_PRE_BUILD_SCRIPT_SUB_PATH=a=b,c=d' || return 1
  assert_github_output_line 'HOOK_PRE_TAGGING_TESTS_SCRIPT_SUB_PATH=http://x/y#frag: yes' || return 1
  assert_github_output_line "HOOK_POST_VERSIONS_AND_NAMING_SCRIPT_SUB_PATH=it's \"quoted\"" || return 1
  assert_github_output_line 'HOOK_PRE_DOCKER_PREPARE_SCRIPT_SUB_PATH=back\slash and \n stays' || return 1
  assert_github_output_line 'HOOK_PRE_PACKAGE_PREPARE_SCRIPT_SUB_PATH=*.yaml ? [a-z]' || return 1
  assert_github_output_line $'HOOK_POST_PACKAGE_TESTS_SCRIPT_SUB_PATH=tab\there' || return 1
  assert_github_output_line 'HOOK_PRE_PUBLISH_SCRIPT_SUB_PATH=naïve ✓' || return 1
  assert_github_output_line 'HOOK_POST_BUILD_SCRIPT_SUB_PATH=-n -e looks like echo flags' || return 1

  # A value is data: nothing in it is ever run or expanded
  assert_github_output_line 'HOOK_POST_DOCKER_TESTS_SCRIPT_SUB_PATH=$(touch pwned) `touch pwned2` ${HOME}' || return 1
  [[ ! -e "${TEST_DIR}/pwned" && ! -e "${TEST_DIR}/pwned2" ]] || return 1

  # The field after all of those is still under its own name
  assert_github_output_line 'MANIFESTS_SUB_PATH=after the awkward ones' || return 1

  # Nothing to export: the empty string, null, an empty map and an empty list
  assert_not_exported "TAG_VERSION_SOURCE_SUB_PATH" || return 1
  assert_not_exported "TAG_VERSION_SOURCE_TWO_PREFIX_PARTS" || return 1
  assert_not_exported "TAG_VERSION_SOURCE_CUSTOM_PATTERN" || return 1
  assert_not_exported "TAG_VERSION_PREFIX_PARTS" || return 1

  # As it is today, not by design: the quoted strings "null", "{}" and "[]"
  # are skipped as if they were the real thing
  assert_not_exported "TOKEN_NAME_VALIDATION" || return 1
  assert_not_exported "TAG_VERSION_SOURCE_TWO_SUB_PATH" || return 1
  assert_not_exported "TAG_VERSION_SOURCE_TWO_FILE_NAME" || return 1

  # As it is today, not by design: a null written as ~ is exported as a tilde
  assert_github_output_line 'TAG_VERSION_SOURCE_FILE_NAME=~' || return 1

  # As it is today, not by design: a value of several lines is written as
  # several lines, the later ones with no name in front of them
  [[ "$(grep -A1 -xF 'METADATA_DESCRIPTION=first line' "${GITHUB_OUTPUT}" | tail -1)" == "second line" ]] || return 1
}

# A plain value where the table expects a map with fields under it. yq finds
# nothing at all down such a path, which must read as absent and must not push
# the fields after it out of step.
@test "mapping table: a plain value where a map is expected reads as absent, and the fields after it are unharmed" {
  cat > "${TEST_DIR}/kaptainpm/final/KaptainPM.yaml" << 'EOF'
apiVersion: kaptain.org/1.10
kind: test-build
spec:
  global:
    release: not-a-map
  main:
    hooks: not-a-map
    manifests:
      subPath: after the plain ones
EOF
  run_script
  [[ "${status}" -eq 0 ]] || { echo "${output}"; return 1; }
  assert_output_contains "Loaded 1 value(s) from KaptainPM.yaml" || return 1
  assert_github_output_line 'MANIFESTS_SUB_PATH=after the plain ones' || return 1
  assert_not_exported "HOOK_PRE_BUILD_SCRIPT_SUB_PATH" || return 1
  assert_not_exported "HOOK_POST_BUILD_SCRIPT_SUB_PATH" || return 1
  assert_not_exported "TAG_VERSION_MAX_PARTS" || return 1
}

# A list where the table expects a map is an error to yq. The load fails, and
# says so, before any mapped field is exported: with a value missing, every
# field after it would be under another field's name.
@test "mapping table: a list where a map is expected fails the load before anything mapped is exported" {
  cat > "${TEST_DIR}/kaptainpm/final/KaptainPM.yaml" << 'EOF'
apiVersion: kaptain.org/1.10
kind: test-build
spec:
  global:
    configSubPath: before the list
  main:
    hooks:
      - a list where a map is expected
EOF
  run_script
  [[ "${status}" -eq 1 ]] || { echo "${output}"; return 1; }
  assert_output_contains "yq did not give one value per field" || return 1
  assert_not_exported "CONFIG_SUB_PATH" || return 1
}

# =============================================================================
# Target registry/namespace resolution (authoritative - no later resolve step)
# =============================================================================

@test "no registry anywhere: fails for normal build kinds" {
  unset DOCKER_TARGET_REGISTRY
  write_pm
  run_script
  [ "${status}" -ne 0 ]
  [[ "$output" == *"No target registry configured and the platform provides no default"* ]] || return 1
}

@test "no registry anywhere: allowed for basic-quality-checks" {
  unset DOCKER_TARGET_REGISTRY
  export BUILD_KIND="basic-quality-checks"
  write_pm "basic-quality-checks"
  run_script
  [ "${status}" -eq 0 ]
  assert_github_output "DOCKER_TARGET_REGISTRY" ""
  [[ "$output" == *"not required for basic-quality-checks"* ]] || return 1
}

@test "no registry anywhere: allowed when targetAllowNoRegistry is true" {
  unset DOCKER_TARGET_REGISTRY
  cat > "${TEST_DIR}/kaptainpm/final/KaptainPM.yaml" << 'EOF'
apiVersion: kaptain.org/1.10
kind: test-build
spec:
  main:
    docker:
      targetAllowNoRegistry: true
EOF
  run_script
  [ "${status}" -eq 0 ]
  assert_github_output "DOCKER_TARGET_REGISTRY" ""
  [[ "$output" == *"exempted by targetAllowNoRegistry"* ]] || return 1
}

# =============================================================================
# Release branch set: incoming presence wins over file config
# =============================================================================

@test "incoming RELEASE_BRANCH trusted, file release config ignored, additional cleared" {
  cat > "${TEST_DIR}/kaptainpm/final/KaptainPM.yaml" << 'YAML'
apiVersion: kaptain.org/1.10
kind: test-build
spec:
  global:
    release:
      branch: trunk
      additionalBranches: main-1.34,main-1.35
YAML
  export RELEASE_BRANCH="origin/main"
  run_script
  [ "${status}" -eq 0 ]
  assert_github_output "RELEASE_BRANCH" "origin/main"
  assert_github_output "ADDITIONAL_RELEASE_BRANCHES" ""
  [[ "$output" == *"file release config ignored"* ]] || return 1
}

# =============================================================================
# Kaptain knob guards
# =============================================================================

@test "KAPTAIN_LOCAL_RELEASE with BUILD_MODE!=local is a hard error" {
  write_pm
  export KAPTAIN_LOCAL_RELEASE=true
  export BUILD_MODE=build_server
  run_script
  [ "${status}" -ne 0 ]
  [[ "$output" == *"requires BUILD_MODE=local"* ]] || return 1
}

@test "KAPTAIN_LOCAL_RELEASE with KAPTAIN_BRANCH_OVERRIDE is a hard error" {
  write_pm
  export KAPTAIN_LOCAL_RELEASE=true
  export BUILD_MODE=local
  export KAPTAIN_BRANCH_OVERRIDE=main-1.34
  run_script
  [ "${status}" -ne 0 ]
  [[ "$output" == *"mutually exclusive"* ]] || return 1
}

@test "exports TOKEN_BUILTIN_MODE from yaml on a permitted kind" {
  export BUILD_KIND="kubernetes-bundle-resources"
  cat > "${TEST_DIR}/kaptainpm/final/KaptainPM.yaml" << 'EOF'
apiVersion: kaptain.org/1.10
kind: kubernetes-bundle-resources
spec:
  global:
    tokens:
      builtinMode: template
EOF
  run_script
  [ "${status}" -eq 0 ]
  assert_github_output "TOKEN_BUILTIN_MODE" "template"
}

@test "TOKEN_BUILTIN_MODE template is rejected on a kind outside the whitelist" {
  export BUILD_KIND="kubernetes-app-docker-dockerfile"
  cat > "${TEST_DIR}/kaptainpm/final/KaptainPM.yaml" << 'EOF'
apiVersion: kaptain.org/1.10
kind: kubernetes-app-docker-dockerfile
spec:
  global:
    tokens:
      builtinMode: template
EOF
  run_script
  [ "${status}" -ne 0 ]
  [[ "$output" == *"builtinMode: template is not valid for kind"* ]] || return 1
}

@test "TOKEN_BUILTIN_MODE standard is accepted on any kind" {
  export BUILD_KIND="kubernetes-app-docker-dockerfile"
  cat > "${TEST_DIR}/kaptainpm/final/KaptainPM.yaml" << 'EOF'
apiVersion: kaptain.org/1.10
kind: kubernetes-app-docker-dockerfile
spec:
  global:
    tokens:
      builtinMode: standard
EOF
  run_script
  [ "${status}" -eq 0 ]
  assert_github_output "TOKEN_BUILTIN_MODE" "standard"
}

# =============================================================================
# Deferred builtin token replay
# =============================================================================

# append_scalar <NAME> <VALUE> [output-sub-path]
append_scalar() {
  local out="${3:-kaptain-out}"
  mkdir -p "${TEST_DIR}/${out}"
  printf 'scalar\0%s\0%s\0' "$1" "$2" >> "${TEST_DIR}/${out}/builtin-tokens-pending"
}

# append_entry <entry> <version> <subdir> <manifests-docker-tag> [digest]
append_entry() {
  mkdir -p "${TEST_DIR}/kaptain-out"
  printf 'entry\0%s\0%s\0%s\0%s\0%s\0' "$1" "$2" "$3" "$4" "${5:-}" \
    >> "${TEST_DIR}/kaptain-out/builtin-tokens-pending"
}

# token_file <subdir/name> [output-sub-path]
token_file() {
  echo "${TEST_DIR}/${2:-kaptain-out}/builtin-resolved-tokens/${1}"
}

@test "deferred tokens replay in UPPER_SNAKE when the style resolves to it: scalars and layer entries" {
  cat > "${TEST_DIR}/kaptainpm/final/KaptainPM.yaml" << 'EOF'
apiVersion: kaptain.org/1.10
kind: test-build
spec:
  global:
    tokens:
      nameStyle: UPPER_SNAKE
EOF
  append_scalar BUILD_TIMESTAMP "2026-06-17T14:32:15Z"
  append_scalar GIT_BRANCH      "main"
  append_entry "layer-github-flow-strict:1.2.3" "1.2.3" layers "1.2.3"

  run_script
  [ "${status}" -eq 0 ]
  [ "$(cat "$(token_file build/BUILD_TIMESTAMP)")" = "2026-06-17T14:32:15Z" ]
  [ "$(cat "$(token_file git/GIT_BRANCH)")" = "main" ]
  # A layer entry honours the resolved name style
  [ "$(cat "$(token_file layers/LAYER_LAYER_GITHUB_FLOW_STRICT_REF)")" = "layer-github-flow-strict:1.2.3" ]
}

# One pending file with a record of every sort, replayed in the default style
# into a dir that an earlier step has already written to.
@test "deferred tokens replay in PascalCase when the style is defaulted: scalars, layer entries, merged, verbatim" {
  write_pm
  append_scalar BUILD_TIMESTAMP     "2026-06-17T14:32:15Z"
  append_scalar IMAGE_BUILD_COMMAND "docker"
  append_scalar KAPTAINPM_METADATA_DESCRIPTION "first line
second line"
  append_scalar BUILD_MODE "local"
  append_entry "ghcr.io/kube-kaptain/layer-github-flow-strict:1.2.3" "1.2.3" layers "1.2.3"
  append_entry "layer-github-flow-strict:1.2.3@sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" "1.2.3" layers "1.2.3" \
    "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
  mkdir -p "${TEST_DIR}/kaptain-out/builtin-resolved-tokens/repository"
  printf '%s' "my-repo" > "${TEST_DIR}/kaptain-out/builtin-resolved-tokens/repository/RepositoryName"

  run_script
  [ "${status}" -eq 0 ]

  # Scalars, in PascalCase and not in UPPER_SNAKE
  [ "$(cat "$(token_file build/BuildTimestamp)")" = "2026-06-17T14:32:15Z" ]
  [ "$(cat "$(token_file image/ImageBuildCommand)")" = "docker" ]
  [ ! -f "$(token_file build/BUILD_TIMESTAMP)" ]

  # Values verbatim, including multi-line and no trailing newline
  [ "$(cat "$(token_file kaptainpm/KaptainpmMetadataDescription)")" = "first line
second line" ]
  [ "$(wc -c < "$(token_file build/BuildMode)" | tr -d ' ')" = "5" ]

  # A layer entry replays into the full four-file set
  local base="layers/LayerGhcrIoKubeKaptainLayerGithubFlowStrict"
  [ "$(cat "$(token_file "${base}Ref")")" = "ghcr.io/kube-kaptain/layer-github-flow-strict:1.2.3" ]
  [ "$(cat "$(token_file "${base}VersionSpec")")" = "1.2.3" ]
  [ "$(cat "$(token_file "${base}Version")")" = "1.2.3" ]
  [ "$(cat "$(token_file "${base}ManifestsDockerTag")")" = "1.2.3" ]

  # A pinned layer entry replays with its Digest token
  [[ "$(cat "$(token_file layers/LayerLayerGithubFlowStrictVersionSpec)")" == "1.2.3" ]] || return 1
  [[ "$(cat "$(token_file layers/LayerLayerGithubFlowStrictDigest)")" == "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" ]] || return 1

  # The replay merges into the existing dir: what was there stays
  [ "$(cat "$(token_file repository/RepositoryName)")" = "my-repo" ]
  [ "$(cat "$(token_file build/BuildMode)")" = "local" ]

  # The pending file is removed once replayed
  [ ! -f "${TEST_DIR}/kaptain-out/builtin-tokens-pending" ]
}

@test "unknown record type fails the build" {
  write_pm
  mkdir -p "${TEST_DIR}/kaptain-out"
  printf 'bogus\0X\0Y\0' > "${TEST_DIR}/kaptain-out/builtin-tokens-pending"

  run_script
  [ "${status}" -ne 0 ]
  [[ "$output" == *"Unknown deferred builtin token record type"* ]]
}

teardown() {
  dump_bats_result
}

# =============================================================================
# Ambiguous numbers: only plain decimal integers are accepted
# =============================================================================

@test "a leading-zero number fails with its path and the ambiguity message" {
  cat > "${TEST_DIR}/kaptainpm/final/KaptainPM.yaml" << 'EOF2'
apiVersion: kaptain.org/1.10
kind: test-build
spec:
  main:
    generators:
      deployment:
        replicas: 017
EOF2
  run_script
  [[ "$status" -eq 1 ]] || return 1
  [[ "$output" == *"spec.main.generators.deployment.replicas: 017 is ambiguous depending on the YAML specification version and could mean more than one value depending on the context. Use decimal."* ]] || return 1
}

@test "every non-decimal number form is reported, including inside lists" {
  cat > "${TEST_DIR}/kaptainpm/final/KaptainPM.yaml" << 'EOF2'
apiVersion: kaptain.org/1.10
kind: test-build
spec:
  forms:
    octal: 0o17
    hex: 0x10
    binary: 0b101
    underscore: 1_000
    plus: +5
    fraction: 3.0
    exponent: 1e2
    nonOctal: 08
    ports:
      - port: 080
EOF2
  run_script
  [[ "$status" -eq 1 ]] || return 1
  local form
  for form in "octal: 0o17" "hex: 0x10" "binary: 0b101" "underscore: 1_000" "plus: +5" \
      "fraction: 3.0" "exponent: 1e2" "nonOctal: 08" "ports.0.port: 080"; do
    [[ "$output" == *"spec.forms.${form} is ambiguous"* ]] || return 1
  done
}

@test "plain decimal numbers and quoted strings are not ambiguous" {
  cat > "${TEST_DIR}/kaptainpm/final/KaptainPM.yaml" << 'EOF2'
apiVersion: kaptain.org/1.10
kind: test-build
spec:
  forms:
    zero: 0
    plain: 17
    negative: -3
    quoted: "017"
    version: "1.0"
EOF2
  run_script
  [[ "$status" -eq 0 ]] || return 1
  [[ "$output" != *"is ambiguous"* ]] || return 1
}

# =============================================================================
# docker.runtime: applied on local builds only, and only if installed
# =============================================================================

# Export a PATH with every tool except podman and docker, then mocks of only
# the named runtimes, so a test decides what is installed whatever the host has.
# Usage: path_with_runtimes [runtime...]
path_with_runtimes() {
  local farm="${TEST_DIR}/path-farm" mocks="${TEST_DIR}/path-mocks" dirs i runtime
  mkdir -p "${farm}" "${mocks}"
  IFS=: read -ra dirs <<< "${PATH}"
  # Later dirs first, so earlier ones win as they do in a PATH lookup
  for ((i = ${#dirs[@]} - 1; i >= 0; i--)); do
    [[ -d "${dirs[i]}" ]] && ln -sf "${dirs[i]}"/* "${farm}/" 2> /dev/null
  done
  rm -f "${farm}/podman" "${farm}/docker"
  for runtime in "$@"; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "${mocks}/${runtime}"
    chmod +x "${mocks}/${runtime}"
  done
  export PATH="${mocks}:${farm}"
}

write_pm_runtime() {
  cat > "${TEST_DIR}/kaptainpm/final/KaptainPM.yaml" << EOF2
apiVersion: kaptain.org/1.10
kind: test-build
spec:
  main:
    docker:
      runtime: ${1}
EOF2
}

@test "runtime: locally an installed runtime becomes IMAGE_BUILD_COMMAND" {
  export BUILD_MODE="local"
  write_pm_runtime docker
  path_with_runtimes podman docker

  run_script
  [[ "$status" -eq 0 ]] || return 1
  assert_github_output "IMAGE_BUILD_COMMAND" "docker"
}

@test "runtime: locally podman is honoured too" {
  export BUILD_MODE="local"
  write_pm_runtime podman
  path_with_runtimes podman

  run_script
  [[ "$status" -eq 0 ]] || return 1
  assert_github_output "IMAGE_BUILD_COMMAND" "podman"
}

@test "runtime: locally a runtime that is not installed fails" {
  export BUILD_MODE="local"
  write_pm_runtime docker
  path_with_runtimes podman

  run_script
  [[ "$status" -eq 1 ]] || return 1
  [[ "$output" == *"spec.main.docker.runtime is docker but docker is not installed"* ]] || return 1
  [[ -z "$(github_output_value IMAGE_BUILD_COMMAND)" ]] || return 1
}

@test "runtime: locally a value other than podman or docker fails" {
  export BUILD_MODE="local"
  write_pm_runtime rm

  run_script
  [[ "$status" -eq 1 ]] || return 1
  [[ "$output" == *"spec.main.docker.runtime must be podman or docker, got: rm"* ]] || return 1
}

@test "runtime: on a build server it is ignored and logged, even if not installed" {
  export BUILD_MODE="build_server"
  write_pm_runtime docker
  path_with_runtimes podman

  run_script
  [[ "$status" -eq 0 ]] || return 1
  [[ "$output" == *'Field .spec.main.docker.runtime = "docker" ignored: a build server always uses podman'* ]] || return 1
  [[ -z "$(github_output_value IMAGE_BUILD_COMMAND)" ]] || return 1
}

@test "runtime: unset leaves IMAGE_BUILD_COMMAND to validate-tooling" {
  export BUILD_MODE="local"
  write_pm

  run_script
  [[ "$status" -eq 0 ]] || return 1
  [[ -z "$(github_output_value IMAGE_BUILD_COMMAND)" ]] || return 1
}

# =============================================================================
# A configured outputSubPath takes over the build's output dir
# =============================================================================

write_pm_output_sub_path() {
  cat > "${TEST_DIR}/kaptainpm/final/KaptainPM.yaml" << EOF2
apiVersion: kaptain.org/1.10
kind: test-build
spec:
  global:
    outputSubPath: '${1}'
EOF2
}

@test "output dir: earlier steps' output moves into the configured dir, push lists and deferred tokens with it" {
  write_pm_output_sub_path custom-out
  mkdir -p "${TEST_DIR}/kaptain-out/earlier-step" "${TEST_DIR}/kaptain-out/docker-push-all"
  printf 'x' > "${TEST_DIR}/kaptain-out/earlier-step/file"
  : > "${TEST_DIR}/kaptain-out/docker-push-all/image-uris"
  export DOCKER_PUSH_IMAGE_LIST_FILE="kaptain-out/docker-push-all/image-uris"
  export DOCKER_PUSH_MANIFEST_LIST_FILE="kaptain-out/docker-push-all/manifest-uris"
  # kaptain-init runs before the configured dir is known, so it records into
  # the dir the build started with
  append_scalar BUILD_MODE "build_server"

  run_script
  [[ "${status}" -eq 0 ]] || return 1
  [[ -f "${TEST_DIR}/custom-out/earlier-step/file" ]] || return 1
  [[ ! -e "${TEST_DIR}/kaptain-out" ]] || return 1
  assert_github_output "OUTPUT_SUB_PATH" "custom-out"

  # The push list paths follow the move
  assert_github_output "DOCKER_PUSH_IMAGE_LIST_FILE" "custom-out/docker-push-all/image-uris"
  assert_github_output "DOCKER_PUSH_MANIFEST_LIST_FILE" "custom-out/docker-push-all/manifest-uris"
  [[ -f "${TEST_DIR}/custom-out/docker-push-all/image-uris" ]] || return 1

  # The replay finds tokens kaptain-init deferred before the configured dir was known
  [[ "$(cat "$(token_file build/BuildMode custom-out)")" == "build_server" ]] || return 1
}

@test "output dir: a stale configured dir from an earlier run is replaced" {
  write_pm_output_sub_path custom-out
  mkdir -p "${TEST_DIR}/custom-out" "${TEST_DIR}/kaptain-out"
  printf 'old' > "${TEST_DIR}/custom-out/stale"
  printf 'new' > "${TEST_DIR}/kaptain-out/fresh"
  run_script
  [[ "${status}" -eq 0 ]] || return 1
  [[ ! -e "${TEST_DIR}/custom-out/stale" ]] || return 1
  [[ -f "${TEST_DIR}/custom-out/fresh" ]] || return 1
}

@test "output dir: a nested configured path is created under its parent" {
  write_pm_output_sub_path build/out
  mkdir -p "${TEST_DIR}/kaptain-out"
  printf 'x' > "${TEST_DIR}/kaptain-out/file"
  run_script
  [[ "${status}" -eq 0 ]] || return 1
  [[ -f "${TEST_DIR}/build/out/file" ]] || return 1
}

@test "output dir: with no starting dir the configured one is just created, and exported" {
  write_pm_output_sub_path custom-out
  run_script
  [[ "${status}" -eq 0 ]] || return 1
  [[ -d "${TEST_DIR}/custom-out" ]] || return 1
  # OUTPUT_SUB_PATH uses the value from the file when present
  assert_github_output "OUTPUT_SUB_PATH" "custom-out"
}

@test "output dir: the same value as the starting dir touches nothing" {
  write_pm_output_sub_path kaptain-out
  mkdir -p "${TEST_DIR}/kaptain-out"
  printf 'keep' > "${TEST_DIR}/kaptain-out/sentinel"
  run_script
  [[ "${status}" -eq 0 ]] || return 1
  [[ -f "${TEST_DIR}/kaptain-out/sentinel" ]] || return 1
  [[ "$output" != *"Moving the build's output dir"* ]] || return 1
}

@test "output dir: unsafe configured paths fail before anything is touched" {
  local value
  for value in /tmp/out out/ './out' 'a/../b' '..' '.' 'a//b' '.git/out' kaptainpm src src/out kaptain-out/inner; do
    write_pm_output_sub_path "${value}"
    mkdir -p "${TEST_DIR}/kaptain-out"
    printf 'keep' > "${TEST_DIR}/kaptain-out/sentinel"
    run_script
    [[ "${status}" -eq 1 ]] || { echo "accepted: ${value}"; return 1; }
    [[ "$output" == *"spec.global.outputSubPath"* ]] || { echo "wrong error for: ${value}"; return 1; }
    [[ -f "${TEST_DIR}/kaptain-out/sentinel" ]] || { echo "touched for: ${value}"; return 1; }
  done
}

@test "output dir: a starting dir nested in the configured one fails" {
  write_pm_output_sub_path out
  export OUTPUT_SUB_PATH="out/inner"
  mkdir -p "${TEST_DIR}/out/inner"
  run_script
  [[ "${status}" -eq 1 ]] || return 1
  assert_output_contains "must not be nested in each other"
  [[ -d "${TEST_DIR}/out/inner" ]] || return 1
}

@test "output dir: a configured dir with git-tracked files fails" {
  local repo="${TEST_DIR}/repo"
  mkdir -p "${repo}/kaptainpm/final" "${repo}/docs"
  cat > "${repo}/kaptainpm/final/KaptainPM.yaml" << 'EOF2'
apiVersion: kaptain.org/1.10
kind: test-build
spec:
  global:
    outputSubPath: docs
EOF2
  printf 'mine' > "${repo}/docs/README.md"
  git -C "${repo}" init -q
  git -C "${repo}" add docs/README.md
  run bash -c "cd '${repo}' && GITHUB_OUTPUT='${GITHUB_OUTPUT}' '${SCRIPT}'"
  [[ "${status}" -eq 1 ]] || return 1
  assert_output_contains "holds files tracked by git"
  [[ -f "${repo}/docs/README.md" ]] || return 1
}

@test "output dir: a configured path through a symlinked parent fails and nothing outside is touched" {
  local outside
  outside=$(create_test_dir "outside")
  mkdir -p "${outside}/out" "${TEST_DIR}/kaptain-out"
  printf 'keep' > "${outside}/out/marker"
  printf 'keep' > "${TEST_DIR}/kaptain-out/sentinel"
  ln -s "${outside}" "${TEST_DIR}/linked"
  write_pm_output_sub_path linked/out
  run_script
  [[ "${status}" -eq 1 ]] || return 1
  assert_output_contains "spec.global.outputSubPath linked/out is or passes through a symbolic link (linked)"
  [[ -f "${outside}/out/marker" ]] || return 1
  [[ ! -e "${outside}/out/sentinel" ]] || return 1
  [[ -f "${TEST_DIR}/kaptain-out/sentinel" ]] || return 1
}

# =============================================================================
# docker.platform - checked on every build, and compared with this host so a
# wrapper can leave the platform setup step out when nothing needs emulation
# =============================================================================

# Usage: write_pm_platform <platforms>
write_pm_platform() {
  cat > "${TEST_DIR}/kaptainpm/final/KaptainPM.yaml" << PM
apiVersion: kaptain.org/1.10
kind: test-build
spec:
  main:
    docker:
      platform: ${1}
PM
}

# Usage: mock_host_arch <machine> - uname -m reports <machine>, anything else
# goes to the real uname
mock_host_arch() {
  local real_uname
  real_uname=$(command -v uname)
  mkdir -p "${TEST_DIR}/mock-bin"
  cat > "${TEST_DIR}/mock-bin/uname" << MOCK
#!/usr/bin/env bash
if [[ "\${1:-}" == "-m" ]]; then echo "${1}"; else "${real_uname}" "\$@"; fi
MOCK
  chmod +x "${TEST_DIR}/mock-bin/uname"
  export PATH="${TEST_DIR}/mock-bin:${PATH}"
}

# Usage: assert_needs_emulation <host-machine> <platforms> <true|false>
assert_needs_emulation() {
  mock_host_arch "${1}"
  write_pm_platform "${2}"
  run_script
  [[ "${status}" -eq 0 ]] || { echo "status ${status} for ${2} on ${1}"; return 1; }
  assert_github_output "DOCKER_QEMU_SETUP_NEEDED" "${3}" || return 1
}

@test "docker.platform: a platform native to the host needs no emulation" {
  assert_needs_emulation x86_64 linux/amd64 false || return 1
  assert_needs_emulation x86_64 linux/386 false || return 1
  assert_needs_emulation aarch64 linux/arm64 false || return 1
  assert_needs_emulation arm64 linux/arm64 false || return 1
}

@test "docker.platform: a platform foreign to the host needs emulation" {
  assert_needs_emulation x86_64 linux/arm64 true || return 1
  assert_needs_emulation aarch64 linux/amd64 true || return 1
  assert_needs_emulation aarch64 linux/386 true || return 1
}

@test "docker.platform: a multi-platform build needs emulation on either host, and the log names the arches" {
  assert_needs_emulation x86_64 linux/amd64,linux/arm64 true || return 1
  assert_output_contains "Docker platform linux/amd64,linux/arm64 on a x86_64 host: emulation needed for arm64" || return 1
  assert_needs_emulation aarch64 linux/arm64,linux/amd64 true || return 1
}

@test "docker.platform: an unrecognised host arch needs emulation for everything" {
  assert_needs_emulation riscv64 linux/amd64 true || return 1
}

@test "docker.platform: not set, the default decides" {
  unset DOCKER_PLATFORM
  mock_host_arch x86_64
  write_pm
  run_script
  [[ "${status}" -eq 0 ]] || return 1
  assert_output_contains "Docker platform linux/amd64 on a x86_64 host: all native"
  assert_github_output "DOCKER_QEMU_SETUP_NEEDED" "false" || return 1
  # Still left for the later steps' own default, as before
  [[ -z "$(github_output_value DOCKER_PLATFORM)" ]] || return 1
}

@test "docker.platform: fails without IMAGE_BUILD_COMMAND" {
  unset IMAGE_BUILD_COMMAND
  write_pm
  run_script
  [[ "${status}" -ne 0 ]] || return 1
  assert_output_contains "IMAGE_BUILD_COMMAND is required"
}

@test "docker.platform: not set in the file, DOCKER_PLATFORM from the environment decides" {
  export DOCKER_PLATFORM="linux/arm64"
  mock_host_arch x86_64
  write_pm
  run_script
  [[ "${status}" -eq 0 ]] || return 1
  assert_github_output "DOCKER_QEMU_SETUP_NEEDED" "true" || return 1
}

@test "docker.platform: the file wins over DOCKER_PLATFORM from the environment" {
  export DOCKER_PLATFORM="linux/arm64"
  mock_host_arch x86_64
  write_pm_platform linux/amd64
  run_script
  [[ "${status}" -eq 0 ]] || return 1
  assert_github_output "DOCKER_QEMU_SETUP_NEEDED" "false" || return 1
}

@test "docker.platform: an invalid value fails the load" {
  write_pm_platform windows/amd64
  run_script
  [[ "${status}" -eq 1 ]] || return 1
  assert_output_contains "Invalid DOCKER_PLATFORM value 'windows/amd64'"
  [[ -z "$(github_output_value DOCKER_QEMU_SETUP_NEEDED)" ]] || return 1
}

@test "docker.platform: linux/386 combined with another platform fails the load" {
  write_pm_platform linux/386,linux/amd64
  run_script
  [[ "${status}" -eq 1 ]] || return 1
  assert_output_contains "Invalid DOCKER_PLATFORM value 'linux/386,linux/amd64'"
}
