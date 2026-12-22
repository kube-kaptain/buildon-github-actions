#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Tests for main/kubernetes-run-package: provenance and contents zips.
# Docker is mocked; the images are not under test.

bats_require_minimum_version 1.5.0

load helpers

SCRIPT="$SCRIPTS_DIR/kubernetes-run-package"

PROVENANCE_STAGES=(
  config-defaults
  config-in-repo
  config-builtins
  config-final
  manifests-aggregated
  manifests-pruned
  image-pull-secrets-generated
  manifests-substituted
  manifests-modified
  manifests-modifier-working
  manifests-checksummed
  manifests-final
)

setup() {
  TEST_DIR=$(create_test_dir "kubernetes-run-package")
  cd "${TEST_DIR}"

  setup_mock_docker
  export MOCK_DOCKER_IMAGE_EXISTS="false" MOCK_DOCKER_IMAGE_INSPECT_EXISTS="false"

  export GITHUB_OUTPUT="${TEST_DIR}/github-output"
  : > "${GITHUB_OUTPUT}"

  export OUTPUT_SUB_PATH="kaptain-out"
  export PROJECT_NAME="run-env-test"
  export BUILD_KIND="kubernetes-run-environment"
  export VERSION="1.0.0"
  export BUILD_MODE="build_server"
  export IMAGE_BUILD_COMMAND="docker"
  export DOCKER_TARGET_REGISTRY="registry.example.com"
  export DOCKER_TARGET_NAMESPACE="team"
  export DOCKER_IMAGE_NAME="run-env-test"
  export DOCKER_TAG="1.0.0"
  export DOCKER_PUSH_IMAGE_LIST_FILE="${TEST_DIR}/image-uris"
  export DOCKER_PUSH_MANIFEST_LIST_FILE="${TEST_DIR}/manifest-uris"
  : > "${DOCKER_PUSH_IMAGE_LIST_FILE}"
  write_secret_encryption_files "${TEST_DIR}" age
  export SECRETS_SUB_PATH="src/secrets"
  mkdir -p "${SECRETS_SUB_PATH}"
  printf '%s' 'ciphertext' > "${SECRETS_SUB_PATH}/DbPassword.age"

  write_stages "kaptain-out/run-environment"
}

write_stages() {
  local base="${1}" dir
  for dir in "${PROVENANCE_STAGES[@]}"; do
    mkdir -p "${base}/${dir}"
    cat > "${base}/${dir}/configmap.yaml" << 'EOF'
apiVersion: v1
kind: ConfigMap
metadata:
  name: app
data:
  mode: plain
EOF
  done
  export ENVIRONMENT_WORKLOAD_CONTENTS_SUB_PATH="${base}/manifests-final"
  mkdir -p kaptain-out/run-consumption-report
  printf 'report: yes\n' > "kaptain-out/run-consumption-report/${PROJECT_NAME}-${VERSION}-consumption-report.yaml"
}

provenance_zip() {
  printf '%s' "kaptain-out/run-package/zip/${PROJECT_NAME}-${VERSION}-environment-provenance.zip"
}

provenance_listing() {
  unzip -Z1 "$(provenance_zip)"
}

@test "run-package: the provenance zip is named environment-provenance and no report zip is built" {
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$(provenance_zip)" ]
  [ "$(find kaptain-out/run-package/zip -name '*consumption-report*' | grep -c .)" -eq 0 ]
  [ "$(find kaptain-out/run-package/zip -name '*workload-contents-provenance*' | grep -c .)" -eq 0 ]
}

@test "run-package: the provenance zip holds the report, every config layer and every manifests stage" {
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  local listing dir
  listing=$(provenance_listing)
  grep -qx "${PROJECT_NAME}-${VERSION}-consumption-report.yaml" <<< "${listing}"
  for dir in "${PROVENANCE_STAGES[@]}"; do
    grep -qx "${dir}/configmap.yaml" <<< "${listing}" || { echo "missing ${dir}"; return 1; }
  done
}

@test "run-package: a stage identical to the one before it is still included" {
  # pruned and modified equal their predecessors.
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  diff -r kaptain-out/run-environment/manifests-aggregated kaptain-out/run-environment/manifests-pruned
  provenance_listing | grep -qx "manifests-pruned/configmap.yaml"
  provenance_listing | grep -qx "manifests-modified/configmap.yaml"
}

@test "run-package: env builds carry the encrypted secret values as config-secrets" {
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  provenance_listing | grep -qx "config-secrets/DbPassword.age"
}

@test "run-package: run-platform builds carry their encrypted secret values as config-secrets too" {
  export PROJECT_NAME="run-platform-test"
  export BUILD_KIND="kubernetes-run-platform-meta-environment"
  export DOCKER_IMAGE_NAME="run-platform-test"
  write_stages "kaptain-out/run-platform-meta-environment"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  provenance_listing | grep -qx "config-secrets/DbPassword.age"
  provenance_listing | grep -qx "manifests-final/configmap.yaml"
}

@test "run-package: the deploy image stages only values of the recorded type" {
  mkdir -p "${SECRETS_SUB_PATH}/Vendor"
  printf '%s' 'ciphertext' > "${SECRETS_SUB_PATH}/Vendor/ApiKey.age"
  printf '%s' 'plaintext' > "${SECRETS_SUB_PATH}/Plain.raw"
  printf '%s' 'ciphertext' > "${SECRETS_SUB_PATH}/.hidden.age"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  local ctx="kaptain-out/run-package/deploy-image-context"
  [ -f "${ctx}/secrets/DbPassword.age" ]
  [ -f "${ctx}/secrets/Vendor/ApiKey.age" ]
  [ ! -e "${ctx}/secrets/Plain.raw" ]
  [ ! -e "${ctx}/secrets/.hidden.age" ]
  grep -qx 'COPY secrets/ /kd/secrets/' "${ctx}/Dockerfile"
  assert_output_contains "Staged 2 '.age' secret value(s) from src/secrets."
}

@test "run-package: an empty recorded type with value-like files present fails" {
  write_secret_encryption_files "${TEST_DIR}" ""
  mkdir -p "${SECRETS_SUB_PATH}/Vendor"
  printf '%s' 'ciphertext' > "${SECRETS_SUB_PATH}/Vendor/ApiKey.sha256.aes256"
  run "$SCRIPT"
  [ "$status" -ne 0 ]
  assert_output_contains "No secret encryption type recorded in kaptain-out/run-aggregate/secret-encryption-type, but src/secrets holds value-like files:"
  assert_output_contains "  DbPassword.age"
  assert_output_contains "  Vendor/ApiKey.sha256.aes256"
}

@test "run-package: an empty recorded type with no values stages no secrets" {
  write_secret_encryption_files "${TEST_DIR}" ""
  rm -rf "${SECRETS_SUB_PATH:?}"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e kaptain-out/run-package/deploy-image-context/secrets ]
  ! grep -q 'COPY secrets/' kaptain-out/run-package/deploy-image-context/Dockerfile
}

@test "run-package: a missing recorded type fails" {
  rm kaptain-out/run-aggregate/secret-encryption-type
  run "$SCRIPT"
  [ "$status" -ne 0 ]
  assert_output_contains "Secret encryption type not found: kaptain-out/run-aggregate/secret-encryption-type"
}

@test "run-package: the deploy image's ENVIRONMENT_TYPE follows the kind" {
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qx 'ENV ENVIRONMENT_TYPE=env' kaptain-out/run-package/deploy-image-context/Dockerfile
  export PROJECT_NAME="run-platform-test"
  export BUILD_KIND="kubernetes-run-platform-meta-environment"
  export DOCKER_IMAGE_NAME="run-platform-test"
  write_stages "kaptain-out/run-platform-meta-environment"
  rm -rf kaptain-out/run-package
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qx 'ENV ENVIRONMENT_TYPE=meta-env' kaptain-out/run-package/deploy-image-context/Dockerfile
}

@test "run-package: a multi-platform deploy image is built per platform, and its plain name listed for a manifest list" {
  export DOCKER_PLATFORM="linux/amd64,linux/arm64"
  local deploy_image="registry.example.com/team/run-env-test:1.0.0"

  run "$SCRIPT"
  [[ "${status}" -eq 0 ]] || { echo "${output}"; return 1; }
  grep -qx -- "${deploy_image}-linux-amd64" "${DOCKER_PUSH_IMAGE_LIST_FILE}" || return 1
  grep -qx -- "${deploy_image}-linux-arm64" "${DOCKER_PUSH_IMAGE_LIST_FILE}" || return 1
  # The plain name is pushed as a manifest list, never as an image
  grep -qx -- "${deploy_image}" "${DOCKER_PUSH_MANIFEST_LIST_FILE}" || return 1
  [[ "$(grep -cx -- "${deploy_image}" "${DOCKER_PUSH_IMAGE_LIST_FILE}")" -eq 0 ]] || return 1
}

@test "run-package: a local docker build that is not a release tags this host's deploy image as the plain name" {
  local host_suffix="linux-amd64"
  case "$(uname -m)" in
    aarch64|arm64) host_suffix="linux-arm64" ;;
  esac
  export BUILD_MODE="local"
  export IS_RELEASE="false"
  export MOCK_DOCKER_IMAGE_INSPECT_EXISTS="true"
  export DOCKER_PLATFORM="linux/amd64,linux/arm64"
  local deploy_image="registry.example.com/team/run-env-test:1.0.0"

  run "$SCRIPT"
  [[ "${status}" -eq 0 ]] || { echo "${output}"; return 1; }
  assert_docker_called "^tag ${deploy_image}-${host_suffix} ${deploy_image}$"
  grep -qx -- "${deploy_image}" "${DOCKER_PUSH_IMAGE_LIST_FILE}" || return 1
  [[ "$(grep -cx -- "${deploy_image}" "${DOCKER_PUSH_MANIFEST_LIST_FILE}" 2> /dev/null)" -eq 0 ]] || return 1
}

@test "run-package: a missing consumption report fails" {
  rm "kaptain-out/run-consumption-report/${PROJECT_NAME}-${VERSION}-consumption-report.yaml"
  run "$SCRIPT"
  [ "$status" -ne 0 ]
  assert_output_contains "Consumption report not found"
}

@test "run-package: the artifacts image carries the contents and provenance zips only" {
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  local context="kaptain-out/run-package/artifacts-image-context"
  [ -f "${context}/${PROJECT_NAME}-${VERSION}-environment-contents.zip" ]
  [ -f "${context}/${PROJECT_NAME}-${VERSION}-environment-provenance.zip" ]
  [ "$(find "${context}" -name '*.zip' | grep -c .)" -eq 2 ]
}

@test "run-package: publishes the provenance zip path and no report zip path" {
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qx "RUN_PROVENANCE_ZIP_FILE=$(provenance_zip)" "${GITHUB_OUTPUT}"
  [ "$(grep -c '^RUN_CONSUMPTION_REPORT_ZIP_FILE=' "${GITHUB_OUTPUT}")" -eq 0 ]
}

# =============================================================================
# Contents zip layout: <project>, <project>-namespaced, <project>-cluster-scoped
# =============================================================================

contents_zip() {
  printf '%s' "kaptain-out/run-package/zip/${PROJECT_NAME}-${VERSION}-environment-contents.zip"
}

contents_listing() {
  unzip -Z1 "$(contents_zip)"
}

contents_readme() {
  unzip -p "$(contents_zip)" README.md
}

write_final_cluster_role() {
  cat > "${ENVIRONMENT_WORKLOAD_CONTENTS_SUB_PATH}/clusterrole.yaml" << 'EOF'
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: app
rules: []
EOF
}

@test "run-package: contents zip without a carve-out holds only the whole set" {
  write_final_cluster_role
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  contents_listing | grep -qx "${PROJECT_NAME}/configmap.yaml"
  contents_listing | grep -qx "${PROJECT_NAME}/clusterrole.yaml"
  [ "$(contents_listing | grep -c -E "^${PROJECT_NAME}-(namespaced|cluster-scoped)/")" -eq 0 ]
  contents_readme | grep -qxF 'Only the first is present: this environment applies its own cluster-scoped resources (`clusterScopedDelegation: self`), so nothing was split out.'
}

@test "run-package: contents zip README says when a delegating environment had nothing to split out" {
  export ENV_CLUSTER_SCOPED_DELEGATION="parent"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(contents_listing | grep -c -E "^${PROJECT_NAME}-(namespaced|cluster-scoped)/")" -eq 0 ]
  contents_readme | grep -qxF 'Only the first is present: this environment delegates its cluster-scoped resources (`clusterScopedDelegation: parent`) but has none, so nothing was split out.'
}

@test "run-package: an env carve-out adds namespaced and cluster-scoped beside the whole set" {
  export ENV_CLUSTER_SCOPED_DELEGATION="parent"
  write_final_cluster_role
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  local listing
  listing=$(contents_listing)
  grep -qx "${PROJECT_NAME}/configmap.yaml" <<< "${listing}"
  grep -qx "${PROJECT_NAME}/clusterrole.yaml" <<< "${listing}"
  grep -qx "${PROJECT_NAME}-namespaced/configmap.yaml" <<< "${listing}"
  [ "$(grep -c "^${PROJECT_NAME}-namespaced/clusterrole.yaml$" <<< "${listing}")" -eq 0 ]
  grep -qx "${PROJECT_NAME}-cluster-scoped/clusterrole.yaml" <<< "${listing}"
  [ "$(grep -c "^${PROJECT_NAME}-cluster-scoped/configmap.yaml$" <<< "${listing}")" -eq 0 ]
  [ "$(grep -c 'cluster-scoped-on-behalf' <<< "${listing}")" -eq 0 ]
  grep -qx "README.md" <<< "${listing}"
  diff <(contents_readme) - << 'EOF'
# run-env-test 1.0.0

Environment contents: the final manifests this environment deploys, as built.

This zip contains up to 3 folders:

- `run-env-test/` - the environment's whole set, as one tree, before any split.
- `run-env-test-namespaced/` - applied by this environment. `/kd/manifests` in the image.
- `run-env-test-cluster-scoped/` - delegated to the run-platform. `/kd/cluster-scoped-on-behalf` in the image.

All three are present: this environment delegates its cluster-scoped resources (`clusterScopedDelegation: parent`).
EOF
}

@test "run-package: a run-platform carries its children's sets under cluster-scoped, not in the whole set" {
  export PROJECT_NAME="run-platform-test"
  export BUILD_KIND="kubernetes-run-platform-meta-environment"
  export DOCKER_IMAGE_NAME="run-platform-test"
  write_stages "kaptain-out/run-platform-meta-environment"
  mkdir -p kaptain-out/contents/cluster-scoped-on-behalf/run-child
  cat > kaptain-out/contents/cluster-scoped-on-behalf/run-child/namespace.yaml << 'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: run-child
EOF
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  local listing
  listing=$(contents_listing)
  grep -qx "${PROJECT_NAME}-cluster-scoped/run-child/namespace.yaml" <<< "${listing}"
  [ "$(grep -c "^${PROJECT_NAME}/run-child/" <<< "${listing}")" -eq 0 ]
  [ "$(grep -c "^${PROJECT_NAME}-namespaced/" <<< "${listing}")" -eq 0 ]
  contents_readme | grep -qxF -e '- `run-platform-test/` - the run-platform'"'"'s whole set including its own set and one set per child environment. `/kd/manifests` in the image.'
  contents_readme | grep -qxF 'Both are present: child environments delegating cluster-scoped resources: run-child.'
}

@test "run-package: contents zip README says when no child environment delegates" {
  export PROJECT_NAME="run-platform-test"
  export BUILD_KIND="kubernetes-run-platform-meta-environment"
  export DOCKER_IMAGE_NAME="run-platform-test"
  write_stages "kaptain-out/run-platform-meta-environment"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  contents_readme | grep -qx '# run-platform-test 1.0.0'
  contents_readme | grep -qxF 'Only the first is present: no child environment delegates its cluster-scoped resources.'
}

teardown() {
  dump_bats_result
}

# =============================================================================
# /kd/bin: the environment's own files and files contributed during the build
# =============================================================================

CTX="kaptain-out/run-package/deploy-image-context"
CONTRIB_BIN="kaptain-out/run-package/bin"

@test "run-package: src/bin and contributed files reach /kd/bin with their modes" {
  mkdir -p src/bin "${CONTRIB_BIN}/sub"
  printf '#!/usr/bin/env bash\necho own\n' > src/bin/notify-info-own
  chmod 755 src/bin/notify-info-own
  printf '#!/usr/bin/env bash\necho contributed\n' > "${CONTRIB_BIN}/deploy"
  chmod 755 "${CONTRIB_BIN}/deploy"
  printf 'data\n' > "${CONTRIB_BIN}/sub/plain.txt"
  chmod 644 "${CONTRIB_BIN}/sub/plain.txt"
  run "$SCRIPT"
  [[ "$status" -eq 0 ]] || return 1
  [[ -x "${CTX}/bin/notify-info-own" ]] || return 1
  [[ -x "${CTX}/bin/deploy" ]] || return 1
  [[ -f "${CTX}/bin/sub/plain.txt" && ! -x "${CTX}/bin/sub/plain.txt" ]] || return 1
  grep -qx 'COPY bin/ /kd/bin/' "${CTX}/Dockerfile" || return 1
  assert_output_contains "Staged 1 file(s) for /kd/bin from src/bin"
  assert_output_contains "Staged 2 file(s) for /kd/bin from ${CONTRIB_BIN}"
}

@test "run-package: a file in both src/bin and the contributed dir fails, listing each" {
  mkdir -p src/bin "${CONTRIB_BIN}"
  printf 'a' > src/bin/one
  printf 'a' > src/bin/two
  printf 'b' > "${CONTRIB_BIN}/one"
  printf 'b' > "${CONTRIB_BIN}/two"
  printf 'b' > "${CONTRIB_BIN}/three"
  run "$SCRIPT"
  [[ "$status" -eq 1 ]] || return 1
  assert_output_contains "Files supplied by both src/bin and ${CONTRIB_BIN}:"
  assert_output_contains "  one"
  assert_output_contains "  two"
  [[ "$output" != *"  three"* ]] || return 1
}

@test "run-package: a symlink in a /kd/bin source fails" {
  mkdir -p "${CONTRIB_BIN}"
  ln -s /etc/passwd "${CONTRIB_BIN}/sneaky"
  run "$SCRIPT"
  [[ "$status" -eq 1 ]] || return 1
  assert_output_contains "sneaky: a symbolic link"
}

@test "run-package: with no /kd/bin files there is no bin COPY" {
  mkdir -p src/bin "${CONTRIB_BIN}"
  run "$SCRIPT"
  [[ "$status" -eq 0 ]] || return 1
  [[ ! -e "${CTX}/bin" ]] || return 1
  [[ "$(grep -c 'COPY bin/' "${CTX}/Dockerfile")" -eq 0 ]] || return 1
}

@test "run-package: run-platform builds take /kd/bin files too" {
  export BUILD_KIND="kubernetes-run-platform-meta-environment"
  export PROJECT_NAME="run-platform-test"
  export DOCKER_IMAGE_NAME="run-platform-test"
  write_stages "kaptain-out/run-platform-meta-environment"
  mkdir -p src/bin
  printf 'x' > src/bin/extra
  run "$SCRIPT"
  [[ "$status" -eq 0 ]] || return 1
  [[ -f "${CTX}/bin/extra" ]] || return 1
  grep -qx 'COPY bin/ /kd/bin/' "${CTX}/Dockerfile" || return 1
}
