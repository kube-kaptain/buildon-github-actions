#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)

bats_require_minimum_version 1.5.0

load helpers

setup() {
  setup_mock_docker
  # Local storage clean by default; tests override to simulate stale bindings
  export MOCK_DOCKER_IMAGE_INSPECT_EXISTS=false
  export MOCK_DOCKER_IMAGE_EXISTS=false
  local base_dir=$(create_test_dir "docker-dockerfile")
  export GITHUB_OUTPUT="$base_dir/output"
  # Create a test directory with Dockerfile
  export TEST_DIR="$base_dir/src"
  mkdir -p "$TEST_DIR"
  echo "FROM alpine:3.21" > "$TEST_DIR/Dockerfile"
  # Create output directory for substitution
  export OUTPUT_DIR="$base_dir/target"
  mkdir -p "$OUTPUT_DIR"
}

teardown() {
  dump_bats_result
  :
}

# Required env vars for most tests
set_required_env() {
  export DOCKER_TARGET_REGISTRY="ghcr.io"
  export DOCKER_IMAGE_NAME="test/my-repo"
  export DOCKER_TAG="1.0.0"
  export VERSION="1.0.0"
  export VERSION_MAJOR="1"
  export VERSION_MINOR="0"
  export VERSION_PATCH="0"
  export VERSION_2_PART="1.0"
  export VERSION_3_PART="1.0.0"
  export VERSION_4_PART="1.0.0.0"
  export VERSION_DNS_SAFE="1-0-0"
  export VERSION_2_PART_DNS_SAFE="1-0"
  export VERSION_3_PART_DNS_SAFE="1-0-0"
  export VERSION_4_PART_DNS_SAFE="1-0-0-0"
  export GIT_TAG="v1.0.0"
  export PROJECT_NAME="my-repo"
  export DOCKERFILE_SUB_PATH="$TEST_DIR"
  export OUTPUT_SUB_PATH="$OUTPUT_DIR"
  export DOCKER_PUSH_IMAGE_LIST_FILE="${OUTPUT_SUB_PATH}/docker-push-all/image-uris"
  export DOCKER_PUSH_MANIFEST_LIST_FILE="${OUTPUT_SUB_PATH}/docker-push-all/manifest-uris"
  mkdir -p "$(dirname "$DOCKER_PUSH_IMAGE_LIST_FILE")"
  export DOCKERFILE_SQUASH="no"
  export IMAGE_BUILD_COMMAND="docker"
  export IS_RELEASE="true"
  export REPOSITORY_OWNER="kube-kaptain"
  export REPOSITORY_NAME="my-repo"
  export BUILD_MODE="build_server"
}

@test "assembles target URI without namespace" {
  set_required_env

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -eq 0 ]
  assert_var_equals "DOCKER_TARGET_IMAGE_FULL_URI" "ghcr.io/test/my-repo:1.0.0"
}

@test "assembles target URI with namespace" {
  set_required_env
  export DOCKER_TARGET_NAMESPACE="kube-kaptain"

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -eq 0 ]
  assert_var_equals "DOCKER_TARGET_IMAGE_FULL_URI" "ghcr.io/kube-kaptain/test/my-repo:1.0.0"
  assert_docker_called "--build-arg DOCKER_NAMESPACE=kube-kaptain"
}

@test "calls docker build with correct args" {
  set_required_env

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -eq 0 ]
  # Check key parts of the build command - now uses substituted path
  assert_docker_called "build --platform linux/amd64 -f $OUTPUT_DIR/docker/substituted/Dockerfile -t ghcr.io/test/my-repo:1.0.0"
  assert_docker_called "$OUTPUT_DIR/docker/substituted"
}

@test "uses default platform linux/amd64" {
  set_required_env

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -eq 0 ]
  assert_docker_called "--platform linux/amd64"
}

@test "uses custom single platform" {
  set_required_env
  export DOCKER_PLATFORM="linux/arm64"

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -eq 0 ]
  assert_docker_called "--platform linux/arm64"
  assert_docker_called "--build-arg DOCKER_PLATFORM=linux/arm64"
  assert_docker_called "--build-arg DOCKER_PLATFORM_CPU_ARCHITECTURE=arm64"
}

@test "does not push (build only)" {
  set_required_env

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -eq 0 ]
  assert_docker_not_called "push"
}

@test "fails when DOCKER_TARGET_REGISTRY missing" {
  export BUILD_MODE="build_server"
  export IMAGE_BUILD_COMMAND="docker"
  export DOCKER_IMAGE_NAME="test/my-repo"
  export DOCKER_TAG="1.0.0"
  export DOCKERFILE_SUB_PATH="$TEST_DIR"
  export DOCKER_PUSH_IMAGE_LIST_FILE="$OUTPUT_DIR/docker-push-all/image-uris"
  export DOCKER_PUSH_MANIFEST_LIST_FILE="$OUTPUT_DIR/docker-push-all/manifest-uris"
  mkdir -p "$(dirname "$DOCKER_PUSH_IMAGE_LIST_FILE")"

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -ne 0 ]
  assert_output_contains "DOCKER_TARGET_REGISTRY"
}

@test "fails when Dockerfile directory not found" {
  set_required_env
  export DOCKERFILE_SUB_PATH="/nonexistent/path"

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -ne 0 ]
  assert_output_contains "Dockerfile directory not found"
}

@test "fails when Dockerfile not in directory" {
  set_required_env
  rm "$TEST_DIR/Dockerfile"

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -ne 0 ]
  assert_output_contains "Dockerfile not found in build context"
}

@test "fails when Dockerfile has wrong case" {
  set_required_env
  rm "$TEST_DIR/Dockerfile"
  echo "FROM alpine:3.21" > "$TEST_DIR/dockerfile"

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -ne 0 ]
  assert_output_contains "wrong case"
}

@test "adds standard build args" {
  set_required_env

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -eq 0 ]
  assert_docker_called "--build-arg VERSION=1.0.0"
  assert_docker_called "--build-arg PROJECT_NAME=my-repo"
  assert_docker_called "--build-arg DOCKER_TAG=1.0.0"
  assert_docker_called "--build-arg DOCKER_IMAGE_NAME=test/my-repo"
  assert_docker_called "--build-arg DOCKER_REGISTRY=ghcr.io"
  assert_docker_called "--build-arg DOCKER_NAMESPACE="
  assert_docker_called "--build-arg DOCKER_PLATFORM=linux/amd64"
  assert_docker_called "--build-arg DOCKER_PLATFORM_CPU_ARCHITECTURE=amd64"
  assert_docker_called "--build-arg REPOSITORY_OWNER=kube-kaptain"
  assert_docker_called "--build-arg REPOSITORY_NAME=my-repo"
}

@test "adds standard labels automatically" {
  set_required_env

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -eq 0 ]
  assert_docker_called "--label version=1.0.0"
  assert_docker_called "--label image.name=test/my-repo"
  # build.datetime label should be present with ISO 8601 UTC format
  assert_docker_called "--label build.datetime="
}

@test "adds --squash when DOCKERFILE_SQUASH=squash with podman" {
  set_required_env
  export DOCKERFILE_SQUASH="squash"
  export IMAGE_BUILD_COMMAND="podman"

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -eq 0 ]
  assert_docker_called "--squash"
}

@test "adds --squash-all when DOCKERFILE_SQUASH=squash-all with podman" {
  set_required_env
  export DOCKERFILE_SQUASH="squash-all"
  export IMAGE_BUILD_COMMAND="podman"

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -eq 0 ]
  assert_docker_called "--squash-all"
}

@test "defaults DOCKERFILE_SQUASH to squash" {
  set_required_env
  unset DOCKERFILE_SQUASH
  export IMAGE_BUILD_COMMAND="podman"

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -eq 0 ]
  assert_docker_called "--squash"
}

@test "forces no squash with warning when IMAGE_BUILD_COMMAND=docker" {
  set_required_env
  export BUILD_MODE="local"
  export DOCKERFILE_SQUASH="squash"
  export IMAGE_BUILD_COMMAND="docker"

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -eq 0 ]
  assert_docker_not_called "--squash"
  assert_output_contains "docker 29+ does not support it"
}

@test "no squash flag when DOCKERFILE_SQUASH=no" {
  set_required_env
  export DOCKERFILE_SQUASH="no"
  export IMAGE_BUILD_COMMAND="podman"

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -eq 0 ]
  assert_docker_not_called "--squash"
}

@test "fails when DOCKERFILE_SQUASH has invalid value" {
  set_required_env
  export DOCKERFILE_SQUASH="false"

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -ne 0 ]
  assert_output_contains "Invalid DOCKERFILE_SQUASH value 'false'"
  assert_output_contains "must be: squash, squash-all, or no"
}

@test "uses substituted directory as context" {
  set_required_env

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -eq 0 ]
  # Context should be the substituted directory
  assert_docker_called "$OUTPUT_DIR/docker/substituted"
}

@test "fails when image already exists" {
  set_required_env
  export BUILD_MODE="build_server"
  # Make manifest inspect succeed (image exists)
  export MOCK_DOCKER_MANIFEST_EXISTS="true"

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -ne 0 ]
  assert_output_contains "already exists"
}

@test "always checks for existing image" {
  set_required_env
  export BUILD_MODE="build_server"

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -eq 0 ]
  # Should have called manifest inspect (the mock returns non-zero by default)
  assert_docker_called "manifest inspect"
}

@test "skips existence checks for local build" {
  set_required_env
  export BUILD_MODE="local"
  export MOCK_DOCKER_MANIFEST_EXISTS="true"

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -eq 0 ]
  assert_output_contains "Skipping existence checks for local build"
}

@test "adds --no-cache by default" {
  set_required_env
  unset DOCKERFILE_NO_CACHE

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -eq 0 ]
  assert_docker_called "--no-cache"
}

@test "skips --no-cache when DOCKERFILE_NO_CACHE=false" {
  set_required_env
  export DOCKERFILE_NO_CACHE="false"

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -eq 0 ]
  assert_docker_not_called "--no-cache"
}

@test "substitutes tokens in Dockerfile" {
  set_required_env
  # Create Dockerfile with token
  echo 'FROM ${TargetRegistry}/${TargetNamespace}/base:1.0' > "$TEST_DIR/Dockerfile"
  export DOCKER_TARGET_NAMESPACE="my-org"

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -eq 0 ]
  # Check that substitution happened in the copied file
  run cat "$OUTPUT_DIR/docker/substituted/Dockerfile"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ghcr.io/my-org/base:1.0"* ]] || return 1
}

@test "copies all files from docker directory" {
  set_required_env
  # Add extra files
  echo "#!/bin/bash" > "$TEST_DIR/entrypoint.sh"
  echo "some config" > "$TEST_DIR/config.txt"

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -eq 0 ]
  # Check all files were copied
  [ -f "$OUTPUT_DIR/docker/substituted/Dockerfile" ]
  [ -f "$OUTPUT_DIR/docker/substituted/entrypoint.sh" ]
  [ -f "$OUTPUT_DIR/docker/substituted/config.txt" ]
}

@test "copies dotfiles from docker directory" {
  set_required_env
  echo "node_modules" > "$TEST_DIR/.dockerignore"
  echo "secret" > "$TEST_DIR/.env.example"

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -eq 0 ]
  [ -f "$OUTPUT_DIR/docker/substituted/.dockerignore" ]
  [ -f "$OUTPUT_DIR/docker/substituted/.env.example" ]
}

@test "substitutes tokens in specified files" {
  set_required_env
  export DOCKER_TARGET_NAMESPACE="my-org"
  export DOCKERFILE_SUBSTITUTION_FILES="Dockerfile,config.sh"
  # Create files with tokens
  echo 'FROM alpine:3.21' > "$TEST_DIR/Dockerfile"
  echo 'REGISTRY=${TargetRegistry}' > "$TEST_DIR/config.sh"

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -eq 0 ]
  # Check substitution in config file
  run cat "$OUTPUT_DIR/docker/substituted/config.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"REGISTRY=ghcr.io"* ]] || return 1
}

@test "only substitutes files in substitution list" {
  set_required_env
  export DOCKER_TARGET_NAMESPACE="my-org"
  # Default DOCKERFILE_SUBSTITUTION_FILES is just Dockerfile
  # Create files with tokens
  echo 'FROM alpine:3.21' > "$TEST_DIR/Dockerfile"
  echo 'REGISTRY=${TargetRegistry}' > "$TEST_DIR/config.sh"

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -eq 0 ]
  # config.sh should NOT be substituted (not in list)
  run cat "$OUTPUT_DIR/docker/substituted/config.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *'REGISTRY=${TargetRegistry}'* ]] || return 1
}

@test "uses user config tokens from src/config" {
  set_required_env
  # Create user config
  mkdir -p "$TEST_DIR/../config"
  echo "my-custom-value" > "$TEST_DIR/../config/MyToken"
  export CONFIG_SUB_PATH="$TEST_DIR/../config"
  # Create Dockerfile with user token
  echo 'ENV MY_VAR=${MyToken}' > "$TEST_DIR/Dockerfile"

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -eq 0 ]
  # Check substitution happened
  run cat "$OUTPUT_DIR/docker/substituted/Dockerfile"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ENV MY_VAR=my-custom-value"* ]] || return 1

}

# === Multi-platform tests ===

@test "multi-platform builds both architectures with arch-suffixed tags" {
  set_required_env
  export DOCKER_PLATFORM="linux/amd64,linux/arm64"
  # Create per-platform Dockerfile directories
  export DOCKERFILE_SUB_PATH_LINUX_AMD64="$TEST_DIR"
  export DOCKERFILE_SUB_PATH_LINUX_ARM64="$TEST_DIR"

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -eq 0 ]
  assert_docker_called "build --platform linux/amd64"
  assert_docker_called "-t ghcr.io/test/my-repo:1.0.0-linux-amd64"
  assert_docker_called "--build-arg DOCKER_PLATFORM=linux/amd64"
  assert_docker_called "--build-arg DOCKER_PLATFORM_CPU_ARCHITECTURE=amd64"
  assert_docker_called "build --platform linux/arm64"
  assert_docker_called "-t ghcr.io/test/my-repo:1.0.0-linux-arm64"
  assert_docker_called "--build-arg DOCKER_PLATFORM=linux/arm64"
  assert_docker_called "--build-arg DOCKER_PLATFORM_CPU_ARCHITECTURE=arm64"
}

@test "multi-platform registers arch URIs in image-uris" {
  set_required_env
  export DOCKER_PLATFORM="linux/amd64,linux/arm64"
  export DOCKERFILE_SUB_PATH_LINUX_AMD64="$TEST_DIR"
  export DOCKERFILE_SUB_PATH_LINUX_ARM64="$TEST_DIR"

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -eq 0 ]

  [ -f "$DOCKER_PUSH_IMAGE_LIST_FILE" ]
  run cat "$DOCKER_PUSH_IMAGE_LIST_FILE"
  [[ "$output" == *"ghcr.io/test/my-repo:1.0.0-linux-amd64"* ]] || return 1
  [[ "$output" == *"ghcr.io/test/my-repo:1.0.0-linux-arm64"* ]] || return 1
}

@test "multi-platform registers base URI in manifest-uris" {
  set_required_env
  export DOCKER_PLATFORM="linux/amd64,linux/arm64"
  export DOCKERFILE_SUB_PATH_LINUX_AMD64="$TEST_DIR"
  export DOCKERFILE_SUB_PATH_LINUX_ARM64="$TEST_DIR"

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -eq 0 ]

  local manifest_file="${OUTPUT_SUB_PATH}/docker-push-all/manifest-uris"
  [ -f "$manifest_file" ]
  run cat "$manifest_file"
  [[ "$output" == *"ghcr.io/test/my-repo:1.0.0"* ]] || return 1
}

@test "multi-platform outputs base URI as DOCKER_TARGET_IMAGE_FULL_URI" {
  set_required_env
  export DOCKER_PLATFORM="linux/amd64,linux/arm64"
  export DOCKERFILE_SUB_PATH_LINUX_AMD64="$TEST_DIR"
  export DOCKERFILE_SUB_PATH_LINUX_ARM64="$TEST_DIR"

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -eq 0 ]
  assert_var_equals "DOCKER_TARGET_IMAGE_FULL_URI" "ghcr.io/test/my-repo:1.0.0"
}

@test "multi-platform: a local docker build that is not a release tags this host's image as the plain name" {
  local host_suffix="linux-amd64"
  case "$(uname -m)" in
    aarch64|arm64) host_suffix="linux-arm64" ;;
  esac
  set_required_env
  export BUILD_MODE="local"
  export IS_RELEASE="false"
  export MOCK_DOCKER_IMAGE_INSPECT_EXISTS=true
  export DOCKER_PLATFORM="linux/amd64,linux/arm64"
  export DOCKERFILE_SUB_PATH_LINUX_AMD64="$TEST_DIR"
  export DOCKERFILE_SUB_PATH_LINUX_ARM64="$TEST_DIR"

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -eq 0 ]
  assert_docker_called "^tag ghcr.io/test/my-repo:1.0.0-${host_suffix} ghcr.io/test/my-repo:1.0.0$"
  grep -qx "ghcr.io/test/my-repo:1.0.0" "${DOCKER_PUSH_IMAGE_LIST_FILE}"
  [ ! -s "${DOCKER_PUSH_MANIFEST_LIST_FILE}" ]
  # What the build says it made is the plain name, which now exists here
  assert_var_equals "DOCKER_TARGET_IMAGE_FULL_URI" "ghcr.io/test/my-repo:1.0.0"
}

@test "multi-platform rejects unsupported platform" {
  set_required_env
  export DOCKER_PLATFORM="linux/amd64,linux/s390x"
  export DOCKERFILE_SUB_PATH_LINUX_AMD64="$TEST_DIR"

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [ "$status" -ne 0 ]
  assert_output_contains "Unsupported platform"
}

@test "a FROM tag@digest pin that does not match its tag stops the build" {
  set_required_env
  # The mock's image inspect returns no Ids, which can never verify a pin
  echo "FROM alpine:3.21.3@sha256:a8560b36e8b8210634f77d9f7f9efd7ffa463e380b75e2e74aff4511df3ef88c" > "$TEST_DIR/Dockerfile"

  run "$SCRIPTS_DIR/docker-build-dockerfile"
  [[ "$status" -ne 0 ]] || return 1
  [[ "$output" == *"Digest mismatch for linux/amd64"* ]] || return 1
  assert_docker_called "pull --platform linux/amd64 alpine:3.21.3"
  assert_docker_not_called "build --platform"
}
