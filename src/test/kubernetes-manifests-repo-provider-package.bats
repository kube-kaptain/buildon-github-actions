#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Tests for the kubernetes-manifests-repo-provider-package selector script

bats_require_minimum_version 1.5.0

load helpers

setup() {
  setup_mock_docker
  # Local storage clean by default; tests override to simulate stale bindings
  export MOCK_DOCKER_IMAGE_INSPECT_EXISTS=false
  export MOCK_DOCKER_IMAGE_EXISTS=false
  export IMAGE_BUILD_COMMAND="docker"
  export BUILD_MODE="build_server"
  local base_dir=$(create_test_dir "k8s-repo-pkg")
  export GITHUB_OUTPUT="$base_dir/output"
  export TEST_ZIP_DIR="$base_dir/zip"
  mkdir -p "$TEST_ZIP_DIR"
  export TEST_ZIP_NAME="test-manifests.zip"
  echo "test content" > "$TEST_ZIP_DIR/$TEST_ZIP_NAME"
  export TEST_CONTRACT_ZIP_NAME="test-contract.zip"
  echo "test contract" > "$TEST_ZIP_DIR/$TEST_CONTRACT_ZIP_NAME"
  export OUTPUT_SUB_PATH="$base_dir/target"
  export DOCKER_PUSH_IMAGE_LIST_FILE="${OUTPUT_SUB_PATH}/docker-push-all/image-uris"
  export DOCKER_PUSH_MANIFEST_LIST_FILE="${OUTPUT_SUB_PATH}/docker-push-all/manifest-uris"
  mkdir -p "$OUTPUT_SUB_PATH"
  mkdir -p "$(dirname "$DOCKER_PUSH_IMAGE_LIST_FILE")"
}

teardown() {
  dump_bats_result
  :
}

@test "defaults to docker when MANIFESTS_REPO_PROVIDER_TYPE not set" {
  unset MANIFESTS_REPO_PROVIDER_TYPE
  export MANIFESTS_ZIP_SUB_PATH="$TEST_ZIP_DIR"
  export MANIFESTS_ZIP_FILE_NAME="$TEST_ZIP_NAME"
  export CONTRACT_ZIP_SUB_PATH="$TEST_ZIP_DIR"
  export CONTRACT_ZIP_FILE_NAME="$TEST_CONTRACT_ZIP_NAME"
  export DOCKER_TARGET_REGISTRY="ghcr.io"
  export DOCKER_IMAGE_NAME="test/my-repo"
  export DOCKER_TAG="1.0.0"
  export VERSION="1.0.0"
  export PROJECT_NAME="my-repo"

  run "$SCRIPTS_DIR/kubernetes-manifests-repo-provider-package"
  [ "$status" -eq 0 ]
  assert_output_contains "Selected repo provider: docker"
  assert_output_contains "Kubernetes Manifests Repo Provider Package: Docker"
}

@test "fails when MANIFESTS_REPO_PROVIDER_TYPE is unknown" {
  export MANIFESTS_REPO_PROVIDER_TYPE="nonexistent"

  run "$SCRIPTS_DIR/kubernetes-manifests-repo-provider-package"
  [ "$status" -ne 0 ]
  assert_output_contains "Unknown repo provider type: nonexistent"
  assert_output_contains "Available:"
}

@test "dispatches to docker repo provider when explicit" {
  export MANIFESTS_REPO_PROVIDER_TYPE="docker"
  export MANIFESTS_ZIP_SUB_PATH="$TEST_ZIP_DIR"
  export MANIFESTS_ZIP_FILE_NAME="$TEST_ZIP_NAME"
  export CONTRACT_ZIP_SUB_PATH="$TEST_ZIP_DIR"
  export CONTRACT_ZIP_FILE_NAME="$TEST_CONTRACT_ZIP_NAME"
  export DOCKER_TARGET_REGISTRY="ghcr.io"
  export DOCKER_IMAGE_NAME="test/my-repo"
  export DOCKER_TAG="1.0.0"
  export VERSION="1.0.0"
  export PROJECT_NAME="my-repo"

  run "$SCRIPTS_DIR/kubernetes-manifests-repo-provider-package"
  [ "$status" -eq 0 ]
  assert_output_contains "Selected repo provider: docker"
  assert_output_contains "Kubernetes Manifests Repo Provider Package: Docker"
}

@test "lists available repo providers on error" {
  export MANIFESTS_REPO_PROVIDER_TYPE="nonexistent"

  run "$SCRIPTS_DIR/kubernetes-manifests-repo-provider-package"
  [ "$status" -ne 0 ]
  # Should list the available repo providers
  assert_output_contains "docker"
}
