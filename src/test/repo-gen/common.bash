#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# common.bash - Shared functions for repo generation scripts
#
# There are two sets of fixture bundles, the same scenarios in each:
#   ../fixtures         SHA-1 repos, what git init makes by default
#   ../fixtures-sha256  SHA-256 repos
#
# A run makes one set and leaves the other alone. Which one follows the
# object format of the repos, and git init takes that from GIT_DEFAULT_HASH:
#
#   gen-tagging-scenarios.bash                          # the SHA-1 set
#   GIT_DEFAULT_HASH=sha256 gen-tagging-scenarios.bash  # the SHA-256 set
#
# Bundles are not reproducible byte for byte (commit times differ), so only
# regenerate a set when its scenarios change.
#

set -euo pipefail

# Initialize a new repo in the given directory
init_repo() {
  local dir="$1"
  mkdir -p "$dir"
  cd "$dir"
  git init --quiet
  git config user.email "test@example.com"
  git config user.name "Test User"
}

# Create a commit with a file
commit_file() {
  local filename="$1"
  local content="$2"
  local message="$3"
  echo "$content" > "$filename"
  git add "$filename"
  git commit --quiet -m "$message"
}

# Create an annotated tag (with 1s delay to ensure unique timestamps)
create_tag() {
  local tag="$1"
  local message="${2:-Test tag}"
  sleep 1
  git tag -m "$message" "$tag" HEAD
}

# Bundle the repo to fixtures. A SHA-256 repo goes to the SHA-256 set beside
# the given dir, so the SHA-1 set is never overwritten by one.
bundle_repo() {
  local name="$1"
  local fixtures_dir="${2:-$(dirname "$0")/../fixtures}"
  if [[ "$(git rev-parse --show-object-format)" == "sha256" ]]; then
    fixtures_dir="${fixtures_dir}-sha256"
  fi
  mkdir -p "$fixtures_dir"
  git bundle create "$fixtures_dir/${name}.bundle" --all
  echo "Created bundle: $fixtures_dir/${name}.bundle"
}

# Log what we're doing
log() {
  echo ">>> $*" >&2
}
