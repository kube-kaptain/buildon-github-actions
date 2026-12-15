#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# download-and-enforce-environment-content-data-schemas.bash - Download the
# environment content data schemas and enforce no drift
#
# Pulls the spec-environment-content-data-schema OCI image for the version
# declared in src/schemas/environment-content-data/version, extracts the two
# schemas (the index and the part), and copies them into
# src/schemas/environment-content-data/. The files already have the version in
# their names, so they are copied as they are.
# Verifies via git diff that the committed schemas match upstream exactly.
#
set -euo pipefail

SCHEMAS_DIR="src/schemas/environment-content-data"
VERSION_FILE="${SCHEMAS_DIR}/version"

if [[ ! -f "${VERSION_FILE}" ]]; then
  echo "ERROR: Schema version file not found: ${VERSION_FILE}" >&2
  exit 1
fi

SCHEMA_VERSION=$(cat "${VERSION_FILE}")
if [[ -z "${SCHEMA_VERSION}" ]]; then
  echo "ERROR: Schema version file is empty" >&2
  exit 1
fi

echo "Environment content data schema version: ${SCHEMA_VERSION}"

# Supply defaults for direct local runs
IMAGE_BUILD_COMMAND="${IMAGE_BUILD_COMMAND:-podman}"
export IMAGE_BUILD_COMMAND
BUILD_PLATFORM="${BUILD_PLATFORM:-local}"
export BUILD_PLATFORM

SCHEMA_IMAGE="ghcr.io/kube-kaptain/spec/spec-environment-content-data-schema:${SCHEMA_VERSION}"
echo "Schema image: ${SCHEMA_IMAGE}"

UTIL_DIR="src/scripts/util"
OCI_EXTRACT="${UTIL_DIR}/extract-oci-image"

if [[ ! -x "${OCI_EXTRACT}" ]]; then
  echo "ERROR: extract-oci-image not found or not executable: ${OCI_EXTRACT}" >&2
  exit 1
fi

# Staging directory for extracted files
OUTPUT_SUB_PATH="${OUTPUT_SUB_PATH:-kaptain-out}"
STAGING_DIR="${OUTPUT_SUB_PATH}/environment-content-data-schema-download/${SCHEMA_VERSION}"
rm -rf "${STAGING_DIR}"
mkdir -p "${STAGING_DIR}"

echo "Extracting schemas to staging: ${STAGING_DIR}"

"${OCI_EXTRACT}" "${SCHEMA_IMAGE}" "${STAGING_DIR}"

# One schema for the index and one for a part, each already versioned in its
# filename
EXPECTED_SCHEMAS=(
  "spec-environment-content-data-schema-index-${SCHEMA_VERSION}.json"
  "spec-environment-content-data-schema-part-${SCHEMA_VERSION}.json"
)
for expected_schema in "${EXPECTED_SCHEMAS[@]}"; do
  if [[ ! -f "${STAGING_DIR}/${expected_schema}" ]]; then
    echo "ERROR: Expected schema file not found after extraction: ${expected_schema}" >&2
    exit 1
  fi
done

echo "Schema files extracted successfully"

# Remove old schema files (preserve version file)
rm -f "${SCHEMAS_DIR}"/spec-environment-content-data-schema*.json

# Copy the extracted files as they are (they already have the version in
# their names)
for expected_schema in "${EXPECTED_SCHEMAS[@]}"; do
  cp "${STAGING_DIR}/${expected_schema}" "${SCHEMAS_DIR}/"
  echo "Installed: ${expected_schema}"
done

echo "Schemas installed to ${SCHEMAS_DIR}/"
ls -la "${SCHEMAS_DIR}"/spec-environment-content-data-schema*.json

# Enforce: committed schemas must match upstream. A schema that has never been
# committed is drift too, and git diff alone says nothing of an untracked file.
drifted=$(git status --porcelain -- "${SCHEMAS_DIR}/")
if [[ -z "${drifted}" ]]; then
  echo "Environment content data schemas are up to date with upstream"
else
  if [[ "${BUILD_MODE:-local}" == "local" ]]; then
    echo "WARNING: Schema drift detected: committed environment content data schemas do not match upstream release ${SCHEMA_VERSION}" >&2
    echo "${drifted}"
  else
    echo "ERROR: Schema drift detected: committed environment content data schemas do not match upstream release ${SCHEMA_VERSION}" >&2
    echo "${drifted}"
    exit 1
  fi
fi
