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
  export IMAGE_BUILD_COMMAND="docker"
  export BUILD_MODE="build_server"
  export VERSION="1.0.0"
  export PROJECT_NAME="my-repo"
  local base_dir=$(create_test_dir "docker-pkg-multi-arch")
  export GITHUB_OUTPUT="$base_dir/output"
  export OUTPUT_SUB_PATH="$base_dir/target"
  export DOCKER_PUSH_IMAGE_LIST_FILE="${OUTPUT_SUB_PATH}/docker-push-all/image-uris"
  export DOCKER_PUSH_MANIFEST_LIST_FILE="${OUTPUT_SUB_PATH}/docker-push-all/manifest-uris"
  mkdir -p "$(dirname "$DOCKER_PUSH_IMAGE_LIST_FILE")"
  # Create content directory with test files
  export CONTENT_DIR="$base_dir/content"
  mkdir -p "$CONTENT_DIR"
  echo "test data" > "$CONTENT_DIR/data.yaml"
}

teardown() {
  dump_bats_result
  :
}

# The suffix of the per-arch image for this host, as the stand-in prefers it
host_suffix() {
  case "$(uname -m)" in
    aarch64|arm64) echo "linux-arm64" ;;
    *)             echo "linux-amd64" ;;
  esac
}

# The suffix of the other per-arch image
other_suffix() {
  case "$(host_suffix)" in
    linux-arm64) echo "linux-amd64" ;;
    *)           echo "linux-arm64" ;;
  esac
}

# === Basic functionality ===

@test "builds both architectures" {
  run "$UTIL_DIR/docker-package-multi-arch" "$CONTENT_DIR" "ghcr.io/test/my-repo:1.0.0-rcd"
  [ "$status" -eq 0 ]
  assert_docker_called "build --platform linux/amd64 .* -t ghcr.io/test/my-repo:1.0.0-rcd-linux-amd64"
  assert_docker_called "build --platform linux/arm64 .* -t ghcr.io/test/my-repo:1.0.0-rcd-linux-arm64"
}

@test "registers arch-specific URIs in image-uris" {
  run "$UTIL_DIR/docker-package-multi-arch" "$CONTENT_DIR" "ghcr.io/test/my-repo:1.0.0-rcd"
  [ "$status" -eq 0 ]

  [ -f "$DOCKER_PUSH_IMAGE_LIST_FILE" ]
  run cat "$DOCKER_PUSH_IMAGE_LIST_FILE"
  [[ "$output" == *"ghcr.io/test/my-repo:1.0.0-rcd-linux-amd64"* ]] || return 1
  [[ "$output" == *"ghcr.io/test/my-repo:1.0.0-rcd-linux-arm64"* ]] || return 1
}

@test "registers base URI in manifest-uris" {
  run "$UTIL_DIR/docker-package-multi-arch" "$CONTENT_DIR" "ghcr.io/test/my-repo:1.0.0-rcd"
  [ "$status" -eq 0 ]

  local manifest_file="${OUTPUT_SUB_PATH}/docker-push-all/manifest-uris"
  [ -f "$manifest_file" ]
  run cat "$manifest_file"
  [[ "$output" == *"ghcr.io/test/my-repo:1.0.0-rcd"* ]] || return 1
}

@test "registers the base URI beside image-uris when OUTPUT_SUB_PATH is relocated" {
  # As the deploy-manifests block runs it: its own OUTPUT_SUB_PATH, the shared push list.
  local shared_push_dir
  shared_push_dir=$(dirname "$DOCKER_PUSH_IMAGE_LIST_FILE")
  export OUTPUT_SUB_PATH="${OUTPUT_SUB_PATH}/run-image-deploy-manifests/pipeline"
  run "$UTIL_DIR/docker-package-multi-arch" "$CONTENT_DIR" "ghcr.io/test/my-repo:1.0.0-manifests"
  [ "$status" -eq 0 ]
  grep -qx "ghcr.io/test/my-repo:1.0.0-manifests" "${shared_push_dir}/manifest-uris"
  [ ! -e "${OUTPUT_SUB_PATH}/docker-push-all/manifest-uris" ]
}

# === Dockerfile generation ===

@test "generates Dockerfile with FROM scratch by default" {
  run "$UTIL_DIR/docker-package-multi-arch" "$CONTENT_DIR" "ghcr.io/test/my-repo:1.0.0-rcd"
  [ "$status" -eq 0 ]

  local dockerfile="${OUTPUT_SUB_PATH}/docker-package-multi-arch/content/Dockerfile"
  [ -f "$dockerfile" ]
  run cat "$dockerfile"
  [[ "$output" == *"FROM scratch"* ]] || return 1
}

@test "generates COPY entries for all content files" {
  echo "more data" > "$CONTENT_DIR/extra.txt"

  run "$UTIL_DIR/docker-package-multi-arch" "$CONTENT_DIR" "ghcr.io/test/my-repo:1.0.0-rcd"
  [ "$status" -eq 0 ]

  local dockerfile="${OUTPUT_SUB_PATH}/docker-package-multi-arch/content/Dockerfile"
  run cat "$dockerfile"
  [[ "$output" == *"COPY data.yaml /data.yaml"* ]] || return 1
  [[ "$output" == *"COPY extra.txt /extra.txt"* ]] || return 1
}

@test "uses custom base image when PACKAGE_BASE_IMAGE set" {
  export PACKAGE_BASE_IMAGE="alpine:3.21"

  run "$UTIL_DIR/docker-package-multi-arch" "$CONTENT_DIR" "ghcr.io/test/my-repo:1.0.0-rcd"
  [ "$status" -eq 0 ]

  local dockerfile="${OUTPUT_SUB_PATH}/docker-package-multi-arch/content/Dockerfile"
  run cat "$dockerfile"
  [[ "$output" == *"FROM alpine:3.21"* ]] || return 1
}

# === Labels ===

@test "adds standard labels to generated Dockerfile" {
  run "$UTIL_DIR/docker-package-multi-arch" "$CONTENT_DIR" "ghcr.io/test/my-repo:1.0.0-rcd"
  [ "$status" -eq 0 ]

  local dockerfile="${OUTPUT_SUB_PATH}/docker-package-multi-arch/content/Dockerfile"
  run cat "$dockerfile"
  [[ "$output" == *'LABEL version="1.0.0"'* ]] || return 1
  [[ "$output" == *'LABEL project.name="my-repo"'* ]] || return 1
  [[ "$output" == *'LABEL image.name="test/my-repo"'* ]] || return 1
  [[ "$output" == *'LABEL image.tag="1.0.0-rcd"'* ]] || return 1
  [[ "$output" == *'LABEL image.uri="ghcr.io/test/my-repo:1.0.0-rcd"'* ]] || return 1
}

# === Error handling ===

@test "fails when content directory does not exist" {
  run "$UTIL_DIR/docker-package-multi-arch" "/nonexistent/path" "ghcr.io/test/my-repo:1.0.0-rcd"
  [ "$status" -ne 0 ]
  assert_output_contains "Content directory not found"
}

@test "fails when no arguments provided" {
  run "$UTIL_DIR/docker-package-multi-arch"
  [ "$status" -ne 0 ]
}

# === Output messages ===

@test "outputs header with content dir and base URI" {
  run "$UTIL_DIR/docker-package-multi-arch" "$CONTENT_DIR" "ghcr.io/test/my-repo:1.0.0-rcd"
  [ "$status" -eq 0 ]
  assert_output_contains "Docker Package Multi-Arch"
  assert_output_contains "Base URI: ghcr.io/test/my-repo:1.0.0-rcd"
  assert_output_contains "Base image: scratch"
}

@test "outputs completion message" {
  run "$UTIL_DIR/docker-package-multi-arch" "$CONTENT_DIR" "ghcr.io/test/my-repo:1.0.0-rcd"
  [ "$status" -eq 0 ]
  assert_output_contains "Docker package multi-arch complete"
}

@test "outputs generated Dockerfile" {
  run "$UTIL_DIR/docker-package-multi-arch" "$CONTENT_DIR" "ghcr.io/test/my-repo:1.0.0-rcd"
  [ "$status" -eq 0 ]
  assert_output_contains "Generated Dockerfile:"
}

# === Podman support ===

@test "works with podman as IMAGE_BUILD_COMMAND" {
  export IMAGE_BUILD_COMMAND="podman"

  run "$UTIL_DIR/docker-package-multi-arch" "$CONTENT_DIR" "ghcr.io/test/my-repo:1.0.0-rcd"
  [ "$status" -eq 0 ]
  assert_docker_called "build --platform linux/amd64 .* -t ghcr.io/test/my-repo:1.0.0-rcd-linux-amd64"
}

# === Per-arch differentiator ===

@test "passes per-platform --label to differentiate per-arch image digests" {
  run "$UTIL_DIR/docker-package-multi-arch" "$CONTENT_DIR" "ghcr.io/test/my-repo:1.0.0-rcd"
  [ "$status" -eq 0 ]
  assert_docker_called "build --platform linux/amd64 --label kaptain.org/platform=linux/amd64"
  assert_docker_called "build --platform linux/arm64 --label kaptain.org/platform=linux/arm64"
}

@test "generated Dockerfile does not COPY itself" {
  run "$UTIL_DIR/docker-package-multi-arch" "$CONTENT_DIR" "ghcr.io/test/my-repo:1.0.0-rcd"
  [ "$status" -eq 0 ]

  local dockerfile="${OUTPUT_SUB_PATH}/docker-package-multi-arch/content/Dockerfile"
  [ -f "$dockerfile" ]

  # Content files must still be copied
  run grep "COPY data.yaml /data.yaml" "$dockerfile"
  [ "$status" -eq 0 ]

  # The generated Dockerfile must not list itself
  run grep "COPY Dockerfile" "$dockerfile"
  [ "$status" -ne 0 ]
}

# === Local storage collision handling ===

@test "build server fails when target already exists in local storage" {
  export MOCK_DOCKER_IMAGE_INSPECT_EXISTS=true

  run "$UTIL_DIR/docker-package-multi-arch" "$CONTENT_DIR" "ghcr.io/test/my-repo:1.0.0-rcd"
  [ "$status" -ne 0 ]
  assert_output_contains "already exists in local storage"
}

@test "podman local build removes stale manifest list binding before manifest create" {
  export IMAGE_BUILD_COMMAND="podman"
  export BUILD_MODE="local"
  export MOCK_DOCKER_LOCAL_MANIFEST_EXISTS=true

  run "$UTIL_DIR/docker-package-multi-arch" "$CONTENT_DIR" "ghcr.io/test/my-repo:1.0.0-rcd"
  [ "$status" -eq 0 ]
  assert_docker_called "manifest rm ghcr.io/test/my-repo:1.0.0-rcd"
  assert_docker_called "manifest create ghcr.io/test/my-repo:1.0.0-rcd"
}

@test "podman local build untags stale image binding before manifest create" {
  export IMAGE_BUILD_COMMAND="podman"
  export BUILD_MODE="local"
  export MOCK_DOCKER_IMAGE_EXISTS=true

  run "$UTIL_DIR/docker-package-multi-arch" "$CONTENT_DIR" "ghcr.io/test/my-repo:1.0.0-rcd"
  [ "$status" -eq 0 ]
  assert_docker_called "untag ghcr.io/test/my-repo:1.0.0-rcd"
  assert_docker_called "manifest create ghcr.io/test/my-repo:1.0.0-rcd"
}

@test "podman local build with clean storage neither removes nor untags" {
  export IMAGE_BUILD_COMMAND="podman"
  export BUILD_MODE="local"

  run "$UTIL_DIR/docker-package-multi-arch" "$CONTENT_DIR" "ghcr.io/test/my-repo:1.0.0-rcd"
  [ "$status" -eq 0 ]
  assert_docker_not_called "manifest rm"
  assert_docker_not_called "untag"
}

@test "podman build server fails clearly when name bound to a local image at manifest create" {
  export IMAGE_BUILD_COMMAND="podman"
  export MOCK_DOCKER_IMAGE_EXISTS=true

  run "$UTIL_DIR/docker-package-multi-arch" "$CONTENT_DIR" "ghcr.io/test/my-repo:1.0.0-rcd"
  [ "$status" -ne 0 ]
  assert_output_contains "bound to a local image"
  # A manifest list that was not made is not listed for pushing
  [ ! -s "${DOCKER_PUSH_MANIFEST_LIST_FILE}" ]
}

@test "podman build lists the plain name once its manifest list is made" {
  export IMAGE_BUILD_COMMAND="podman"

  run "$UTIL_DIR/docker-package-multi-arch" "$CONTENT_DIR" "ghcr.io/test/my-repo:1.0.0-rcd"
  [ "$status" -eq 0 ]
  assert_docker_called "manifest create ghcr.io/test/my-repo:1.0.0-rcd"
  [ "$(cat "${DOCKER_PUSH_MANIFEST_LIST_FILE}")" = "ghcr.io/test/my-repo:1.0.0-rcd" ]
}

# === Docker has no local manifest list: a local build's stand-in ===

# The mock docker, but with no image whose name ends in one of the given
# suffixes. Usage: docker_lacking <suffix>...
docker_lacking() {
  local lacking="${OUTPUT_SUB_PATH}/lacking-bin"
  mkdir -p "${lacking}"
  cat > "${lacking}/docker" << EOF
#!/usr/bin/env bash
if [[ "\$1" == "image" && "\$2" == "inspect" ]]; then
  for suffix in $*; do
    if [[ "\${!#}" == *"\${suffix}" ]]; then
      echo "\$*" >> "\${MOCK_DOCKER_CALLS}"
      exit 1
    fi
  done
fi
exec "${MOCK_BIN_DIR}/docker" "\$@"
EOF
  chmod +x "${lacking}/docker"
  export PATH="${lacking}:${PATH}"
}

@test "docker local build that is not a release tags this host's image as the plain name, and lists it as an image" {
  export BUILD_MODE="local"
  export IS_RELEASE="false"
  export MOCK_DOCKER_IMAGE_INSPECT_EXISTS=true

  run "$UTIL_DIR/docker-package-multi-arch" "$CONTENT_DIR" "ghcr.io/test/my-repo:1.0.0-rcd"
  [ "$status" -eq 0 ]
  assert_docker_called "^tag ghcr.io/test/my-repo:1.0.0-rcd-$(host_suffix) ghcr.io/test/my-repo:1.0.0-rcd$"
  assert_output_contains "Docker cannot create local multi-arch manifests without also pushing!"
  assert_output_contains "Tagged ghcr.io/test/my-repo:1.0.0-rcd-$(host_suffix) as ghcr.io/test/my-repo:1.0.0-rcd in its place: one platform only, for other local builds to use."

  # An image like the per-arch ones, and no manifest list to make or push
  grep -qx "ghcr.io/test/my-repo:1.0.0-rcd" "${DOCKER_PUSH_IMAGE_LIST_FILE}"
  grep -qx "ghcr.io/test/my-repo:1.0.0-rcd-linux-amd64" "${DOCKER_PUSH_IMAGE_LIST_FILE}"
  grep -qx "ghcr.io/test/my-repo:1.0.0-rcd-linux-arm64" "${DOCKER_PUSH_IMAGE_LIST_FILE}"
  [ ! -s "${DOCKER_PUSH_MANIFEST_LIST_FILE}" ]
  assert_docker_not_called "manifest create"
}

@test "docker local build with IS_RELEASE unset is not a release, and gets the stand-in" {
  export BUILD_MODE="local"
  unset IS_RELEASE
  export MOCK_DOCKER_IMAGE_INSPECT_EXISTS=true

  run "$UTIL_DIR/docker-package-multi-arch" "$CONTENT_DIR" "ghcr.io/test/my-repo:1.0.0-rcd"
  [ "$status" -eq 0 ]
  assert_docker_called "^tag ghcr.io/test/my-repo:1.0.0-rcd-$(host_suffix) ghcr.io/test/my-repo:1.0.0-rcd$"
  grep -qx "ghcr.io/test/my-repo:1.0.0-rcd" "${DOCKER_PUSH_IMAGE_LIST_FILE}"
}

@test "docker local build without this host's image tags the other arch as the plain name" {
  export BUILD_MODE="local"
  export IS_RELEASE="false"
  export MOCK_DOCKER_IMAGE_INSPECT_EXISTS=true
  docker_lacking "$(host_suffix)"

  run "$UTIL_DIR/docker-package-multi-arch" "$CONTENT_DIR" "ghcr.io/test/my-repo:1.0.0-rcd"
  [ "$status" -eq 0 ]
  assert_docker_called "^tag ghcr.io/test/my-repo:1.0.0-rcd-$(other_suffix) ghcr.io/test/my-repo:1.0.0-rcd$"
  grep -qx "ghcr.io/test/my-repo:1.0.0-rcd" "${DOCKER_PUSH_IMAGE_LIST_FILE}"
}

@test "docker local build with neither per-arch image fails, and lists no plain name anywhere" {
  export BUILD_MODE="local"
  export IS_RELEASE="false"
  # MOCK_DOCKER_IMAGE_INSPECT_EXISTS is false: nothing is in the local store

  run "$UTIL_DIR/docker-package-multi-arch" "$CONTENT_DIR" "ghcr.io/test/my-repo:1.0.0-rcd"
  [ "$status" -ne 0 ]
  assert_output_contains "No per-platform image to tag as ghcr.io/test/my-repo:1.0.0-rcd: neither ghcr.io/test/my-repo:1.0.0-rcd-linux-amd64 nor ghcr.io/test/my-repo:1.0.0-rcd-linux-arm64 exists locally"
  assert_docker_not_called "tag "
  [ "$(grep -cx "ghcr.io/test/my-repo:1.0.0-rcd" "${DOCKER_PUSH_IMAGE_LIST_FILE}")" -eq 0 ]
  [ ! -s "${DOCKER_PUSH_MANIFEST_LIST_FILE}" ]
}

@test "docker local build fails when the stand-in cannot be tagged, and lists no plain name" {
  export BUILD_MODE="local"
  export IS_RELEASE="false"
  export MOCK_DOCKER_IMAGE_INSPECT_EXISTS=true
  # The mock docker, but one that cannot tag
  local refusing="${OUTPUT_SUB_PATH}/refusing-bin"
  mkdir -p "${refusing}"
  cat > "${refusing}/docker" << EOF
#!/usr/bin/env bash
if [[ "\$1" == "tag" ]]; then
  echo "Error: mock tag failure" >&2
  exit 1
fi
exec "${MOCK_BIN_DIR}/docker" "\$@"
EOF
  chmod +x "${refusing}/docker"
  export PATH="${refusing}:${PATH}"

  run "$UTIL_DIR/docker-package-multi-arch" "$CONTENT_DIR" "ghcr.io/test/my-repo:1.0.0-rcd"
  [ "$status" -ne 0 ]
  assert_output_contains "Failed to tag ghcr.io/test/my-repo:1.0.0-rcd-$(host_suffix) as ghcr.io/test/my-repo:1.0.0-rcd"
  [ "$(grep -cx "ghcr.io/test/my-repo:1.0.0-rcd" "${DOCKER_PUSH_IMAGE_LIST_FILE}")" -eq 0 ]
}

@test "docker local release gets no stand-in: the plain name is listed for the push to make its manifest list" {
  export BUILD_MODE="local"
  export IS_RELEASE="true"
  export MOCK_DOCKER_IMAGE_INSPECT_EXISTS=true

  run "$UTIL_DIR/docker-package-multi-arch" "$CONTENT_DIR" "ghcr.io/test/my-repo:1.0.0-rcd"
  [ "$status" -eq 0 ]
  assert_docker_not_called "tag "
  assert_output_contains "Only per-platform images are available."
  [ "$(cat "${DOCKER_PUSH_MANIFEST_LIST_FILE}")" = "ghcr.io/test/my-repo:1.0.0-rcd" ]
  [ "$(grep -cx "ghcr.io/test/my-repo:1.0.0-rcd" "${DOCKER_PUSH_IMAGE_LIST_FILE}")" -eq 0 ]
}

@test "docker on a build server gets no stand-in either, release or not" {
  # BUILD_MODE is build_server and IS_RELEASE unset, from setup
  run "$UTIL_DIR/docker-package-multi-arch" "$CONTENT_DIR" "ghcr.io/test/my-repo:1.0.0-rcd"
  [ "$status" -eq 0 ]
  assert_docker_not_called "tag "
  [ "$(cat "${DOCKER_PUSH_MANIFEST_LIST_FILE}")" = "ghcr.io/test/my-repo:1.0.0-rcd" ]
  [ "$(grep -cx "ghcr.io/test/my-repo:1.0.0-rcd" "${DOCKER_PUSH_IMAGE_LIST_FILE}")" -eq 0 ]
}

@test "podman local build makes the manifest list and tags no stand-in" {
  export IMAGE_BUILD_COMMAND="podman"
  export BUILD_MODE="local"
  export IS_RELEASE="false"

  run "$UTIL_DIR/docker-package-multi-arch" "$CONTENT_DIR" "ghcr.io/test/my-repo:1.0.0-rcd"
  [ "$status" -eq 0 ]
  assert_docker_called "manifest create ghcr.io/test/my-repo:1.0.0-rcd"
  assert_docker_not_called "tag "
  [ "$(cat "${DOCKER_PUSH_MANIFEST_LIST_FILE}")" = "ghcr.io/test/my-repo:1.0.0-rcd" ]
  [ "$(grep -cx "ghcr.io/test/my-repo:1.0.0-rcd" "${DOCKER_PUSH_IMAGE_LIST_FILE}")" -eq 0 ]
}
