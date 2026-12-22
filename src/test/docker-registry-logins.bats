#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)

# Tests for docker-registry-logins script

bats_require_minimum_version 1.5.0

load helpers

SCRIPT="$SCRIPTS_DIR/docker-registry-logins"

setup() {
  setup_mock_docker
  export IMAGE_BUILD_COMMAND="docker"
  export BUILD_PLATFORM="github-actions"
  export BUILD_PLATFORM_LOG_PROVIDER="stdout"
  export BUILD_MODE="build_server"
  export SECRET_METHOD="github"
  export SECRETS_JSON='{}'

  TEST_DIR=$(create_test_dir "docker-registry-logins")
  export OUTPUT_SUB_PATH="${TEST_DIR}/target"
  export GITHUB_OUTPUT="${TEST_DIR}/output"
  mkdir -p "${OUTPUT_SUB_PATH}" "$(dirname "${GITHUB_OUTPUT}")"
  : > "${GITHUB_OUTPUT}"

  # Create mock plugin directories matching script's PLUGINS_DIR layout
  MOCK_PLUGINS_DIR="${TEST_DIR}/plugins"
  mkdir -p "${MOCK_PLUGINS_DIR}/secret-value-providers"
  mkdir -p "${MOCK_PLUGINS_DIR}/docker-login-providers"

  # Mock get-secret-github: looks up key from SECRETS_JSON via bash
  cat > "${MOCK_PLUGINS_DIR}/secret-value-providers/get-secret-github" << 'MOCK'
#!/usr/bin/env bash
set -euo pipefail
name="${1}"
# Simple JSON key lookup without jq/yq dependency
value=$(echo "${SECRETS_JSON}" | python3 -c "import sys,json; d=json.load(sys.stdin); v=d.get('${name}',''); print(v)" 2>/dev/null || echo "")
if [[ -z "${value}" ]]; then
  echo "Secret not found: ${name}" >&2
  exit 1
fi
echo "${value}"
MOCK
  chmod +x "${MOCK_PLUGINS_DIR}/secret-value-providers/get-secret-github"

  # Mock docker-login-github-token: args are secret-method registry token actor
  cat > "${MOCK_PLUGINS_DIR}/docker-login-providers/docker-login-github-token" << 'MOCK'
#!/usr/bin/env bash
registry="${2}"
token="${3}"
actor="${4}"
if [[ -z "${token}" ]]; then
  echo "Token not provided" >&2
  exit 1
fi
echo "Logging in to ${registry} with GITHUB_TOKEN..."
echo "${token}" | ${IMAGE_BUILD_COMMAND} login "${registry}" -u "${actor}" --password-stdin
MOCK
  chmod +x "${MOCK_PLUGINS_DIR}/docker-login-providers/docker-login-github-token"

  # Mock docker-login-username-password: logs the action
  cat > "${MOCK_PLUGINS_DIR}/docker-login-providers/docker-login-username-password" << 'MOCK'
#!/usr/bin/env bash
PLUGINS_DIR="$(dirname "${0}")/.."
get_secret="${PLUGINS_DIR}/secret-value-providers/get-secret-${1}"
username=$("${get_secret}" "${3}") || exit 1
password=$("${get_secret}" "${4}") || exit 1
echo "Logging in to ${2} with username/password..."
echo "${password}" | ${IMAGE_BUILD_COMMAND} login "${2}" -u "${username}" --password-stdin
MOCK
  chmod +x "${MOCK_PLUGINS_DIR}/docker-login-providers/docker-login-username-password"

  # Mock docker-login-gcp-gar
  cat > "${MOCK_PLUGINS_DIR}/docker-login-providers/docker-login-gcp-gar" << 'MOCK'
#!/usr/bin/env bash
PLUGINS_DIR="$(dirname "${0}")/.."
get_secret="${PLUGINS_DIR}/secret-value-providers/get-secret-${1}"
sa_key=$("${get_secret}" "${3}") || exit 1
echo "Logging in to Google Artifact Registry..."
echo "${sa_key}" | ${IMAGE_BUILD_COMMAND} login -u _json_key --password-stdin "https://${2}"
MOCK
  chmod +x "${MOCK_PLUGINS_DIR}/docker-login-providers/docker-login-gcp-gar"

  # Mock docker-login-azure-acr
  cat > "${MOCK_PLUGINS_DIR}/docker-login-providers/docker-login-azure-acr" << 'MOCK'
#!/usr/bin/env bash
PLUGINS_DIR="$(dirname "${0}")/.."
get_secret="${PLUGINS_DIR}/secret-value-providers/get-secret-${1}"
client_id=$("${get_secret}" "${3}") || exit 1
client_secret=$("${get_secret}" "${4}") || exit 1
echo "Logging in to Azure ACR..."
echo "${client_secret}" | ${IMAGE_BUILD_COMMAND} login "${2}" -u "${client_id}" --password-stdin
MOCK
  chmod +x "${MOCK_PLUGINS_DIR}/docker-login-providers/docker-login-azure-acr"

  # Mock docker-login-aws-ecr-public: args are secret-method registry access-key-id-secret secret-access-key-secret
  cat > "${MOCK_PLUGINS_DIR}/docker-login-providers/docker-login-aws-ecr-public" << 'MOCK'
#!/usr/bin/env bash
PLUGINS_DIR="$(dirname "${0}")/.."
get_secret="${PLUGINS_DIR}/secret-value-providers/get-secret-${1}"
access_key_id=$("${get_secret}" "${3}") || exit 1
"${get_secret}" "${4}" > /dev/null || exit 1
echo "Logging in to AWS ECR Public ${2} as ${access_key_id} (args: $#)..."
echo "token" | ${IMAGE_BUILD_COMMAND} login --username AWS --password-stdin "${2}"
MOCK
  chmod +x "${MOCK_PLUGINS_DIR}/docker-login-providers/docker-login-aws-ecr-public"

  # Mock docker-login-aws-ecr-public-github-actions-oidc: args are secret-method registry role-arn session-name
  cat > "${MOCK_PLUGINS_DIR}/docker-login-providers/docker-login-aws-ecr-public-github-actions-oidc" << 'MOCK'
#!/usr/bin/env bash
echo "Logging in to AWS ECR Public ${2} via role ${3} session ${4} (args: $#)..."
echo "token" | ${IMAGE_BUILD_COMMAND} login --username AWS --password-stdin "${2}"
MOCK
  chmod +x "${MOCK_PLUGINS_DIR}/docker-login-providers/docker-login-aws-ecr-public-github-actions-oidc"

}

teardown() {
  dump_bats_result
  cleanup_mock_docker
}

run_logins() {
  # Copy the entire scripts tree then overlay mock plugins.
  # log.bash resolves ../plugins relative to itself via BASH_SOURCE,
  # so everything must be real files/dirs - symlinks break path resolution.
  local shim_base="${TEST_DIR}/shim-scripts"
  rm -rf "${shim_base}"
  cp -r "${SCRIPTS_DIR}/.." "${shim_base}"
  # Overlay mock login and secret providers
  cp -f "${MOCK_PLUGINS_DIR}/secret-value-providers/"* "${shim_base}/plugins/secret-value-providers/"
  cp -f "${MOCK_PLUGINS_DIR}/docker-login-providers/"* "${shim_base}/plugins/docker-login-providers/"
  run "${shim_base}/main/docker-registry-logins"
}

@test "docker-registry-logins: fails when DOCKER_REGISTRY_LOGINS not provided" {
  export DOCKER_REGISTRY_LOGINS=""

  run_logins

  [ "$status" -ne 0 ]
  assert_output_contains "DOCKER_REGISTRY_LOGINS is required"
}

@test "docker-registry-logins: github-token type uses token from config" {
  export DOCKER_REGISTRY_LOGINS='{"ghcr.io":{"type":"github-token","token":"test-token","actor":"test-user"}}'

  run_logins

  [ "$status" -eq 0 ]
  assert_output_contains "Logging in to ghcr.io with GITHUB_TOKEN"
  assert_docker_called "login ghcr.io -u test-user --password-stdin"
}

@test "docker-registry-logins: sets up the two push list files for the steps that follow, side by side" {
  export DOCKER_REGISTRY_LOGINS='{"ghcr.io":{"type":"github-token","token":"test-token","actor":"test-user"}}'

  run_logins

  [ "$status" -eq 0 ]
  assert_var_equals "DOCKER_PUSH_IMAGE_LIST_FILE" "${OUTPUT_SUB_PATH}/docker-push-all/image-uris"
  assert_var_equals "DOCKER_PUSH_MANIFEST_LIST_FILE" "${OUTPUT_SUB_PATH}/docker-push-all/manifest-uris"
  [ -d "${OUTPUT_SUB_PATH}/docker-push-all" ]
  grep -qx "DOCKER_PUSH_MANIFEST_LIST_FILE=${OUTPUT_SUB_PATH}/docker-push-all/manifest-uris" "${GITHUB_OUTPUT}"
}

@test "docker-registry-logins: github-token fails without token in config" {
  export DOCKER_REGISTRY_LOGINS='{"ghcr.io":{"type":"github-token","token":"","actor":"test-user"}}'

  run_logins

  [ "$status" -ne 0 ]
}

@test "docker-registry-logins: username-password type with ghcr.io" {
  export DOCKER_REGISTRY_LOGINS='{"ghcr.io":{"type":"username-password","usernameSecret":"GHCR_USER","passwordSecret":"GHCR_PASS"}}'
  export SECRETS_JSON='{"GHCR_USER": "custom-user", "GHCR_PASS": "custom-pass"}'

  run_logins

  [ "$status" -eq 0 ]
  assert_output_contains "Logging in to ghcr.io with username/password"
  assert_docker_called "login ghcr.io -u custom-user --password-stdin"
}

@test "docker-registry-logins: fails on unknown login type" {
  export DOCKER_REGISTRY_LOGINS='{"example.com":{"type":"unknown-type"}}'

  run_logins

  [ "$status" -ne 0 ]
}

@test "docker-registry-logins: fails when required secret is missing" {
  export DOCKER_REGISTRY_LOGINS='{"docker.io":{"type":"username-password","usernameSecret":"MISSING_USER","passwordSecret":"MISSING_PASS"}}'
  export SECRETS_JSON='{}'

  run_logins

  [ "$status" -ne 0 ]
  assert_output_contains "Secret validation failed"
}

@test "docker-registry-logins: processes multiple registries" {
  export DOCKER_REGISTRY_LOGINS='{"docker.io":{"type":"username-password","usernameSecret":"DOCKER_USER","passwordSecret":"DOCKER_PASS"},"quay.io":{"type":"username-password","usernameSecret":"QUAY_USER","passwordSecret":"QUAY_PASS"}}'
  export SECRETS_JSON='{"DOCKER_USER": "user1", "DOCKER_PASS": "pass1", "QUAY_USER": "user2", "QUAY_PASS": "pass2"}'

  run_logins

  [ "$status" -eq 0 ]
  assert_output_contains "Logging in to docker.io with username/password"
  assert_output_contains "Logging in to quay.io with username/password"
  assert_docker_called "login docker.io -u user1 --password-stdin"
  assert_docker_called "login quay.io -u user2 --password-stdin"
}

@test "docker-registry-logins: mixed github-token and username-password" {
  export DOCKER_REGISTRY_LOGINS='{"ghcr.io":{"type":"github-token","token":"gh-token","actor":"gh-user"},"docker.io":{"type":"username-password","usernameSecret":"DOCKER_USER","passwordSecret":"DOCKER_PASS"}}'
  export SECRETS_JSON='{"DOCKER_USER": "myuser", "DOCKER_PASS": "mypass"}'

  run_logins

  [ "$status" -eq 0 ]
  assert_output_contains "Logging in to ghcr.io with GITHUB_TOKEN"
  assert_output_contains "Logging in to docker.io with username/password"
  assert_docker_called "login ghcr.io -u gh-user --password-stdin"
  assert_docker_called "login docker.io -u myuser --password-stdin"
}

@test "docker-registry-logins: aws-ecr-public passes secret names without a region" {
  export DOCKER_REGISTRY_LOGINS='{"public.ecr.aws":{"type":"aws-ecr-public","accessKeyIdSecret":"ECR_KEY_ID","secretAccessKeySecret":"ECR_SECRET"}}'
  export SECRETS_JSON='{"ECR_KEY_ID": "AKIAEXAMPLE", "ECR_SECRET": "shh"}'

  run_logins

  [ "$status" -eq 0 ]
  assert_output_contains "Logging in to AWS ECR Public public.ecr.aws as AKIAEXAMPLE (args: 4)"
  assert_docker_called "login --username AWS --password-stdin public.ecr.aws"
}

@test "docker-registry-logins: aws-ecr-public fails when required secret is missing" {
  export DOCKER_REGISTRY_LOGINS='{"public.ecr.aws":{"type":"aws-ecr-public","accessKeyIdSecret":"ECR_KEY_ID","secretAccessKeySecret":"ECR_SECRET"}}'
  export SECRETS_JSON='{"ECR_KEY_ID": "AKIAEXAMPLE"}'

  run_logins

  [ "$status" -ne 0 ]
  assert_output_contains "ECR_SECRET (public.ecr.aws)"
  assert_output_contains "Secret validation failed"
}

@test "docker-registry-logins: aws-ecr-public-github-actions-oidc passes role and default session name" {
  export DOCKER_REGISTRY_LOGINS='{"public.ecr.aws":{"type":"aws-ecr-public-github-actions-oidc","roleArn":"arn:aws:iam::123456789012:role/push"}}'

  run_logins

  [ "$status" -eq 0 ]
  assert_output_contains "Logging in to AWS ECR Public public.ecr.aws via role arn:aws:iam::123456789012:role/push session github-actions (args: 4)"
  assert_docker_called "login --username AWS --password-stdin public.ecr.aws"
}

@test "docker-registry-logins: aws-ecr-public-github-actions-oidc passes configured session name" {
  export DOCKER_REGISTRY_LOGINS='{"public.ecr.aws":{"type":"aws-ecr-public-github-actions-oidc","roleArn":"arn:aws:iam::123456789012:role/push","sessionName":"release"}}'

  run_logins

  [ "$status" -eq 0 ]
  assert_output_contains "session release (args: 4)"
}

@test "docker-registry-logins (local): warns and exits 0 when DOCKER_REGISTRY_LOGINS unset" {
  export BUILD_MODE="local"
  export DOCKER_REGISTRY_LOGINS=""

  run_logins

  [ "$status" -eq 0 ]
  assert_output_contains "DOCKER_REGISTRY_LOGINS unset"
  assert_output_contains "BUILD_MODE=local"
}

@test "docker-registry-logins (local): warns and exits 0 when SECRET_METHOD unset" {
  export BUILD_MODE="local"
  export DOCKER_REGISTRY_LOGINS='{"ghcr.io":{"type":"github-token","token":"x","actor":"y"}}'
  export SECRET_METHOD=""

  run_logins

  [ "$status" -eq 0 ]
  assert_output_contains "SECRET_METHOD unset"
  assert_output_contains "BUILD_MODE=local"
}

@test "docker-registry-logins (local): warns and skips registry when its secrets are missing" {
  export BUILD_MODE="local"
  export DOCKER_REGISTRY_LOGINS='{"docker.io":{"type":"username-password","usernameSecret":"MISSING_USER","passwordSecret":"MISSING_PASS"}}'
  export SECRETS_JSON='{}'

  run_logins

  [ "$status" -eq 0 ]
  assert_output_contains "Skipping docker.io"
  [[ "$output" != *"Logging in to docker.io"* ]] || return 1
}

@test "docker-registry-logins (local): mixed - logs in to one, skips the other" {
  export BUILD_MODE="local"
  export DOCKER_REGISTRY_LOGINS='{"docker.io":{"type":"username-password","usernameSecret":"DOCKER_USER","passwordSecret":"DOCKER_PASS"},"quay.io":{"type":"username-password","usernameSecret":"MISSING_USER","passwordSecret":"MISSING_PASS"}}'
  export SECRETS_JSON='{"DOCKER_USER": "user1", "DOCKER_PASS": "pass1"}'

  run_logins

  [ "$status" -eq 0 ]
  assert_output_contains "Logging in to docker.io with username/password"
  assert_output_contains "Skipping quay.io"
  assert_docker_called "login docker.io -u user1 --password-stdin"
}

@test "docker-registry-logins (local): warns and continues when route_login itself fails" {
  export BUILD_MODE="local"
  # github-token type bypasses secret validation; the login script fails when token is empty
  export DOCKER_REGISTRY_LOGINS='{"ghcr.io":{"type":"github-token","token":"","actor":"u"},"quay.io":{"type":"username-password","usernameSecret":"QUAY_USER","passwordSecret":"QUAY_PASS"}}'
  export SECRETS_JSON='{"QUAY_USER": "user1", "QUAY_PASS": "pass1"}'

  run_logins

  [ "$status" -eq 0 ]
  assert_output_contains "Login failed for ghcr.io"
  assert_output_contains "Logging in to quay.io with username/password"
}
