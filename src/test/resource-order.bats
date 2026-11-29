#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Tests for the build's default order of kinds for the resource checksum pass,
# src/data/resource-order/default-1.1.txt, through checksum_tree.

bats_require_minimum_version 1.5.0

load helpers

ORDER_FILE="${PROJECT_ROOT}/src/data/resource-order/default-1.1.txt"

setup() {
  TEST_DIR=$(create_test_dir "resource-order")
  source "${LIB_DIR}/resource-checksum.bash"
  mkdir -p "${TEST_DIR}/tree"
  cd "${TEST_DIR}"
}

teardown() {
  dump_bats_result
}

@test "default order file: an IngressClass comes before the Ingress that names it" {
  cat > "${TEST_DIR}/tree/class.yaml" << 'EOF'
kind: IngressClass
metadata:
  name: edge-ingressclass-checksum
spec:
  controller: example.com/c
EOF
  cat > "${TEST_DIR}/tree/ing.yaml" << 'EOF'
kind: Ingress
metadata:
  name: web-ingress-checksum
spec:
  ingressClassName: edge-ingressclass-checksum
EOF
  run checksum_tree "${TEST_DIR}/tree" "${ORDER_FILE}"
  [ "$status" -eq 0 ]
  local class_line ing_line class_name
  class_line=$(grep -n 'edge-ingressclass-checksum ->' <<< "${output}" | cut -d: -f1)
  ing_line=$(grep -n 'web-ingress-checksum ->' <<< "${output}" | cut -d: -f1)
  [ "${class_line}" -lt "${ing_line}" ]
  class_name=$(yq '.metadata.name' "${TEST_DIR}/tree/class.yaml")
  grep -qx "  ingressClassName: ${class_name}" "${TEST_DIR}/tree/ing.yaml"
}
