#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# docker-push-image-list.bash - Requires the two push list files from
# docker-registry-logins: the images to push, and the multi-arch names to push
# as manifest lists.
#
# Both are set once, by that step. A step that later runs under another
# OUTPUT_SUB_PATH (the deploy-manifests block) still gets these paths, and so
# still feeds the one pair of lists docker-push-all reads.
#

DOCKER_PUSH_IMAGE_LIST_FILE="${DOCKER_PUSH_IMAGE_LIST_FILE:?DOCKER_PUSH_IMAGE_LIST_FILE is required - set by docker-registry-logins}"
DOCKER_PUSH_MANIFEST_LIST_FILE="${DOCKER_PUSH_MANIFEST_LIST_FILE:?DOCKER_PUSH_MANIFEST_LIST_FILE is required - set by docker-registry-logins}"
