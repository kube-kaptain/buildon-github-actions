#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# docker-build-shared - Shared functions for docker build scripts
#
# Provides:
#   confirm_target_image_doesnt_exist <uri>  - Check local storage and registry for existing image
#   create_local_manifest_if_supported <uri> - Create local multi-arch manifest (podman only),
#                                             and list it for docker-push-all. A local docker
#                                             build that is not a release gets one per-arch
#                                             image tagged as <uri> in its place
#
# shellcheck disable=SC2154 # Variables set by callers before sourcing

confirm_target_image_doesnt_exist() {
  local image_uri="${1:?Usage: confirm_target_image_doesnt_exist <image-uri>}"
  if [[ "${BUILD_MODE}" == "local" ]]; then
    log "Skipping existence checks for local build: ${image_uri}"
    return 0
  fi
  # Local storage first: a pulled copy or leftover tag on a build server is
  # an anomaly - never silently re-tag over it. image inspect never pulls,
  # and matches manifest lists too (they register as images).
  if ${IMAGE_BUILD_COMMAND} image inspect "${image_uri}" &>/dev/null; then
    log_error "Target image already exists in local storage: ${image_uri}"
    return 1
  fi
  if ${IMAGE_BUILD_COMMAND} manifest inspect "${image_uri}" &>/dev/null; then
    log_error "Target image already exists in registry: ${image_uri}"
    return 1
  fi
  log "Confirmed target image does not exist locally or in registry: ${image_uri}"
  return 0
}

# Create a local multi-arch manifest list after a multi-platform build.
# Only podman supports this: docker requires images to be pushed first, so
# docker users get a warning and manifests are created during push instead.
#
# Either way the name then goes on DOCKER_PUSH_MANIFEST_LIST_FILE, the list
# docker-push-all pushes manifest lists from: podman pushes the one made here,
# docker makes it then. Not listed when this fails.
#
# A local docker build that is not a release will never push, so it would be
# left with nothing at all under the name, and other local builds that use
# what this one makes would not find it. It gets a stand-in: one of the
# per-arch images tagged again as the name, this host's arch if it was built,
# else amd64, else arm64. The name is then an image and goes on
# DOCKER_PUSH_IMAGE_LIST_FILE with the others, where extra tags follow it.
#
# The manifest name must be unbound before create: podman refuses a name
# bound to a manifest list OR a plain image ("already associated with
# image"). Local builds clear whichever stale binding holds the name;
# build servers fail loudly - a bound name on a fresh runner is an anomaly
# (remote existence was already checked up front by
# confirm_target_image_doesnt_exist).
create_local_manifest_if_supported() {
  local manifest_uri="${1}"
  if [[ "${IMAGE_BUILD_COMMAND}" == "podman" ]]; then
    log ""
    if [[ "${BUILD_MODE}" == "build_server" ]]; then
      if ${IMAGE_BUILD_COMMAND} manifest exists "${manifest_uri}" &>/dev/null; then
        log_error "Manifest name already bound to a local manifest list on the build server: ${manifest_uri}"
        return 1
      fi
      if ${IMAGE_BUILD_COMMAND} image exists "${manifest_uri}" &>/dev/null; then
        log_error "Manifest name already bound to a local image on the build server: ${manifest_uri}"
        return 1
      fi
    else
      # untag, never rmi: an image carrying other tags must survive.
      # Manifest check first: manifest lists also register as images.
      if ${IMAGE_BUILD_COMMAND} manifest exists "${manifest_uri}" &>/dev/null; then
        log "Removing stale local manifest list before creating: ${manifest_uri}"
        ${IMAGE_BUILD_COMMAND} manifest rm "${manifest_uri}"
      elif ${IMAGE_BUILD_COMMAND} image exists "${manifest_uri}" &>/dev/null; then
        log "Untagging stale local image before creating: ${manifest_uri}"
        ${IMAGE_BUILD_COMMAND} untag "${manifest_uri}"
      fi
    fi
    log "Creating local manifest: ${manifest_uri}"
    if ${IMAGE_BUILD_COMMAND} manifest create "${manifest_uri}" \
        "containers-storage:${manifest_uri}-linux-amd64" \
        "containers-storage:${manifest_uri}-linux-arm64"; then
      log "Local multi-arch manifest created."
      echo "${manifest_uri}" >> "${DOCKER_PUSH_MANIFEST_LIST_FILE}"
    else
      log_error "Failed to create local manifest for multi arch build, bailing."
      return 1
    fi
  elif [[ "${BUILD_MODE}" == "build_server" || "${IS_RELEASE:-false}" == "true" ]]; then
    log ""
    log_warning "Docker cannot create local multi-arch manifests without also pushing!"
    log_warning "Only per-platform images are available. Switch to podman, for full builds."
    log_warning "Docker is dead. No --squash, no local multi arch builds, no reason to keep."
    # Listed for the push to make from the pushed per-arch images
    echo "${manifest_uri}" >> "${DOCKER_PUSH_MANIFEST_LIST_FILE}"
  else
    local host_suffix=""
    case "$(uname -m)" in
      x86_64|amd64)  host_suffix="linux-amd64" ;;
      aarch64|arm64) host_suffix="linux-arm64" ;;
    esac
    local suffix
    local stand_in=""
    for suffix in ${host_suffix} linux-amd64 linux-arm64; do
      if ${IMAGE_BUILD_COMMAND} image inspect "${manifest_uri}-${suffix}" &>/dev/null; then
        stand_in="${manifest_uri}-${suffix}"
        break
      fi
    done
    log ""
    log_warning "Docker cannot create local multi-arch manifests without also pushing!"
    if [[ -z "${stand_in}" ]]; then
      log_error "No per-platform image to tag as ${manifest_uri}: neither ${manifest_uri}-linux-amd64 nor ${manifest_uri}-linux-arm64 exists locally"
      return 1
    fi
    if ! ${IMAGE_BUILD_COMMAND} tag "${stand_in}" "${manifest_uri}"; then
      log_error "Failed to tag ${stand_in} as ${manifest_uri}"
      return 1
    fi
    log_warning "Tagged ${stand_in} as ${manifest_uri} in its place: one platform only, for other local builds to use."
    log_warning "Docker is dead. No --squash, no local multi arch builds, no reason to keep."
    echo "${manifest_uri}" >> "${DOCKER_PUSH_IMAGE_LIST_FILE}"
  fi
}
