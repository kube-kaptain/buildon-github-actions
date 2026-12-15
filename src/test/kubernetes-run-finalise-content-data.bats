#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Tests for the content data main/kubernetes-run-finalise writes: the record of
# what is in a run's final manifest set (lib/environment-content-data.bash).
# An index ConfigMap binds one or more part ConfigMaps, and the parts hold the
# units and every resource in them.

bats_require_minimum_version 1.5.0

load helpers

SCRIPT="$SCRIPTS_DIR/kubernetes-run-finalise"

FINAL="kaptain-out/run-environment/manifests-final"
# The dir in the set that holds the record's ConfigMaps
CONTENT_DATA="${FINAL}/kaptain-environment-content-data"
# The documents as written, kept beside the ConfigMaps that carry them
WORKSPACE="kaptain-out/run-finalise/content-data"

setup() {
  TEST_DIR=$(create_test_dir "kubernetes-run-finalise-content-data")
  SUBSTITUTED="${TEST_DIR}/kaptain-out/run-environment/manifests-substituted"
  mkdir -p "${SUBSTITUTED}" "${TEST_DIR}/src/secrets"

  export GITHUB_OUTPUT="${TEST_DIR}/github-output"
  : > "${GITHUB_OUTPUT}"

  export OUTPUT_SUB_PATH="kaptain-out"
  write_secret_encryption_files "${TEST_DIR}" age
  export PROJECT_NAME="run-env-test"
  export BUILD_KIND="kubernetes-run-environment"
  export VERSION="1.0.0"
  export BUILD_MODE="build_server"
  export ENVIRONMENT_WORKLOAD_CONTENTS_SUB_PATH="kaptain-out/run-environment/manifests-substituted"
  # Signoffs are another step's business
  export MANIFESTS_TRUSTED_CONTRIBUTORS_ONLY="true"

  setup_mock_decryption_providers

  cd "${TEST_DIR}"
}

teardown() {
  dump_bats_result
}

# A manifest in the set, with nothing in it but what every resource has
# Usage: resource <path> <apiVersion> <kind> <name>
resource() {
  mkdir -p "$(dirname "${SUBSTITUTED}/${1}")"
  printf 'apiVersion: %s\nkind: %s\nmetadata:\n  name: %s\n' "${2}" "${3}" "${4}" > "${SUBSTITUTED}/${1}"
}

# The same, with the rest of the manifest from stdin
# Usage: resource_with <path> <apiVersion> <kind> <name> << 'EOF'
resource_with() {
  resource "$@"
  cat >> "${SUBSTITUTED}/${1}"
}

# What the aggregate step leaves for a child: the contract it was published
# with and the version resolved for it
# Usage: child <dir> <contract kind> <version>
child() {
  mkdir -p "kaptain-out/contents/contracts/${1}"
  printf 'apiVersion: kaptain.org/manifests-contract/1.3\nkind: %s\n' "${2}" \
    > "kaptain-out/contents/contracts/${1}/contract.yaml"
  printf '%s\t%s\n' "${1}" "${3}" >> "kaptain-out/contents/contents-versions.tsv"
}

# The lineage ConfigMap a Kaptain build leaves in what it makes
# Usage: lineage <dir in the set> <app|bundle|product> <version>
lineage() {
  resource_with "${1}/kaptain-${2}-lineage-data.yaml" v1 ConfigMap "${1##*/}-lineage-data" << EOF
  labels:
    kaptain.org/version: "${3}"
EOF
}

# Usage: index <yq expression>
index() {
  yq -r "${1}" "${WORKSPACE}/index.yaml"
}

# Usage: part <number> <yq expression>
part() {
  yq -r "${2}" "${WORKSPACE}/part-${1}.yaml"
}

# One resource of part 1, by its path in the set
# Usage: listed <source path> <yq expression on the resource>
listed() {
  SOURCE_PATH="${1}" yq -r "[.. | select(has(\"sourcePath\")) | select(.sourcePath == strenv(SOURCE_PATH))][0] | ${2}" \
    "${WORKSPACE}/part-1.yaml"
}

# =============================================================================
# The record as a whole
# =============================================================================

@test "content data: an environment gets an index naming one immutable part, with every unit in it" {
  child mailer kubernetes-app-docker-dockerfile 3.1.0
  resource mailer/deployment.yaml apps/v1 Deployment mailer
  resource mailer/clusterrolebinding.yaml rbac.authorization.k8s.io/v1 ClusterRoleBinding mailer-reader
  resource mailer/run-environment-seed-and-compare-marker.yaml v1 ConfigMap mailer-marker

  child shared-config kubernetes-bundle-resources 1.2
  resource shared-config/configmap.yaml v1 ConfigMap shared

  child shop-product kubernetes-product-aggregate 1.4.3
  lineage shop-product product 1.4.3
  lineage shop-product/shop-web app 2.3.1
  resource shop-product/shop-web/deployment.yaml apps/v1 Deployment shop-web
  resource shop-product/shop-web/scaling/horizontalpodautoscaler.yaml autoscaling/v2 HorizontalPodAutoscaler shop-web
  resource shop-product/assets/configmap.yaml v1 ConfigMap shop-assets

  resource third-party/service.yaml v1 Service third-party
  resource networkpolicy-default-deny.yaml networking.k8s.io/v1 NetworkPolicy default-deny
  resource kaptain-image-pull-secrets/secret-ghcr-io.template.yaml v1 Secret ghcr-io

  run "$SCRIPT"
  [[ "${status}" -eq 0 ]] || { echo "${output}"; return 1; }

  # --- The index: which run this is, and the names of its parts ---
  local index_file="${CONTENT_DATA}/kaptain-environment-content-data.yaml"
  [[ "$(yq '.metadata.name' "${index_file}")" == "kaptain-environment-content-data" ]] || return 1
  [[ "$(yq '.metadata.namespace' "${index_file}")" == "run-env-test" ]] || return 1
  [[ "$(yq '.metadata.labels."kaptain.org/role"' "${index_file}")" == "kaptain-environment-content-data" ]] || return 1
  [[ "$(yq '.metadata.labels."kaptain.org/run-kind"' "${index_file}")" == "environment" ]] || return 1
  [[ "$(yq '.metadata.labels."kaptain.org/run-name"' "${index_file}")" == "run-env-test" ]] || return 1
  [[ "$(yq '.metadata.labels."kaptain.org/run-version"' "${index_file}")" == "1.0.0" ]] || return 1
  [[ "$(yq '.immutable' "${index_file}")" == "null" ]] || return 1

  [[ "$(index '.apiVersion')" == "kaptain.org/environment-content-data-index/1.1" ]] || return 1
  [[ "$(index '.kind')" == "environment" ]] || return 1
  [[ "$(index '.name')" == "run-env-test" ]] || return 1
  [[ "$(index '.version')" == "1.0.0" ]] || return 1
  [[ "$(index '.version | tag')" == "!!str" ]] || return 1
  [[ "$(index 'keys | join(",")')" == "apiVersion,kind,name,version,parts" ]] || return 1
  [[ "$(index '.parts | length')" -eq 1 ]] || return 1

  # --- The part: named by its checksum, immutable, no release on it ---
  local part_file="${CONTENT_DATA}/kaptain-environment-content-data-1.yaml"
  local part_name
  part_name=$(yq '.metadata.name' "${part_file}")
  [[ "${part_name}" =~ ^kaptain-environment-content-data-1-[a-z2-7]{5}$ ]] || return 1
  [[ "$(index '.parts[0]')" == "${part_name}" ]] || return 1
  [[ "$(yq '.immutable' "${part_file}")" == "true" ]] || return 1
  [[ "$(yq '.metadata.namespace' "${part_file}")" == "run-env-test" ]] || return 1
  [[ "$(yq '.metadata.labels."kaptain.org/role"' "${part_file}")" == "kaptain-environment-content-data-part" ]] || return 1
  [[ "$(yq '.metadata.labels."kaptain.org/run-name"' "${part_file}")" == "run-env-test" ]] || return 1
  [[ "$(yq '.metadata.labels | has("kaptain.org/run-version")' "${part_file}")" == "false" ]] || return 1
  [[ "$(grep -c '1\.0\.0' "${part_file}")" -eq 0 ]] || return 1
  # What ships is the document that was validated
  [[ "$(yq -r '.data."content-data.yaml"' "${part_file}")" == "$(cat "${WORKSPACE}/part-1.yaml")" ]] || return 1

  [[ "$(part 1 '.apiVersion')" == "kaptain.org/environment-content-data-part/1.1" ]] || return 1
  [[ "$(part 1 '.part')" -eq 1 ]] || return 1

  # --- The units, in name order: dirs by their dir, loose files by their file ---
  [[ "$(part 1 '[.children[].name] | join(" ")')" == "kaptain-environment-content-data kaptain-environment-lineage-data.yaml kaptain-image-pull-secrets mailer networkpolicy-default-deny.yaml shared-config shop-product third-party" ]] || return 1
  [[ "$(part 1 '[.children[].kind] | join(" ")')" == "bundle standalone bundle app standalone bundle product set" ]] || return 1

  # Versions: what the build resolved, and none where nothing says
  [[ "$(part 1 '.children[] | select(.name == "mailer") | .version')" == "3.1.0" ]] || return 1
  [[ "$(part 1 '.children[] | select(.name == "shared-config") | .version')" == "1.2" ]] || return 1
  [[ "$(part 1 '.children[] | select(.name == "shared-config") | .version | tag')" == "!!str" ]] || return 1
  [[ "$(part 1 '.children[] | select(.name == "shop-product") | .version')" == "1.4.3" ]] || return 1
  [[ "$(part 1 '.children[] | select(.name == "third-party") | has("version")')" == "false" ]] || return 1
  [[ "$(part 1 '.children[] | select(.name == "kaptain-image-pull-secrets") | has("version")')" == "false" ]] || return 1

  # --- A product: a dir with lineage data is a unit, one without is the
  # product's own ---
  [[ "$(part 1 '[.children[] | select(.name == "shop-product") | .children[].name] | join(" ")')" == "shop-web" ]] || return 1
  [[ "$(part 1 '.children[] | select(.name == "shop-product") | .children[0].kind')" == "app" ]] || return 1
  [[ "$(part 1 '.children[] | select(.name == "shop-product") | .children[0].version')" == "2.3.1" ]] || return 1
  [[ "$(part 1 '[.children[] | select(.name == "shop-product") | .children[0].resources[].sourcePath] | join(" ")')" == "shop-product/shop-web/deployment.yaml shop-product/shop-web/kaptain-app-lineage-data.yaml shop-product/shop-web/scaling/horizontalpodautoscaler.yaml" ]] || return 1
  [[ "$(part 1 '[.children[] | select(.name == "shop-product") | .resources[].sourcePath] | join(" ")')" == "shop-product/assets/configmap.yaml shop-product/kaptain-product-lineage-data.yaml" ]] || return 1
  # Only a product has units under it
  [[ "$(part 1 '[.children[] | select(has("children")) | .name] | join(" ")')" == "shop-product" ]] || return 1

  # --- Resources: kind, group, name, path, and a mark on a cluster-scoped one ---
  [[ "$(listed mailer/deployment.yaml '.kind + " " + .apiGroup + " " + .name')" == "Deployment apps mailer" ]] || return 1
  [[ "$(listed mailer/deployment.yaml 'has("clusterScoped")')" == "false" ]] || return 1
  [[ "$(listed mailer/deployment.yaml 'has("namespace")')" == "false" ]] || return 1
  [[ "$(listed mailer/clusterrolebinding.yaml '.clusterScoped')" == "true" ]] || return 1
  # The core group has no group
  [[ "$(listed third-party/service.yaml 'has("apiGroup")')" == "false" ]] || return 1

  # --- A loose manifest is a unit of one resource ---
  [[ "$(part 1 '.children[] | select(.name == "networkpolicy-default-deny.yaml") | .resources | length')" -eq 1 ]] || return 1
  [[ "$(listed networkpolicy-default-deny.yaml '.kind + " " + .name')" == "NetworkPolicy default-deny" ]] || return 1

  # --- What the build adds after the set is read is listed under the name
  # it will have ---
  [[ "$(listed kaptain-environment-content-data/kaptain-environment-content-data.yaml '.kind + " " + .name')" == "ConfigMap kaptain-environment-content-data" ]] || return 1
  # The record's own dir is a unit like any other dir, and holds the index alone
  [[ "$(part 1 '.children[] | select(.name == "kaptain-environment-content-data") | .resources | length')" -eq 1 ]] || return 1
  [[ "$(part 1 '.children[] | select(.name == "kaptain-environment-content-data") | has("version")')" == "false" ]] || return 1
  # Nothing of the record is loose at the top of the set
  [[ "$(find "${FINAL}" -maxdepth 1 -name 'kaptain-environment-content-data*.yaml' | grep -c .)" -eq 0 ]] || return 1
  [[ "$(find "${CONTENT_DATA}" -type f | grep -c .)" -eq 2 ]] || return 1
  [[ "$(listed kaptain-environment-lineage-data.yaml '.kind + " " + .name')" == "ConfigMap run-env-test-env-lineage-data" ]] || return 1

  # --- Not listed: a marker file, which is never applied, and the parts ---
  [[ "$(grep -c 'seed-and-compare-marker' "${WORKSPACE}/part-1.yaml")" -eq 0 ]] || return 1
  [[ "$(grep -c 'kaptain-environment-content-data-1' "${WORKSPACE}/part-1.yaml")" -eq 0 ]] || return 1

  assert_output_contains "13 resource(s) in 8 unit(s), in 1 part(s):"
}

@test "content data: a run-platform's own deployer set is an app at the run's version, and a child environment's is an app too" {
  export BUILD_KIND="kubernetes-run-platform-meta-environment"
  export PROJECT_NAME="run-platform-test"
  export VERSION="4.2"
  resource run-platform-test/deployment.yaml apps/v1 Deployment run-platform-test
  child run-env-one kubernetes-run-environment 1.8.0
  resource run-env-one/deployment.yaml apps/v1 Deployment run-env-one
  # No contract for this one: its name says what it is
  resource run-env-two/deployment.yaml apps/v1 Deployment run-env-two

  run "$SCRIPT"
  [[ "${status}" -eq 0 ]] || { echo "${output}"; return 1; }

  [[ "$(index '.kind')" == "run-platform" ]] || return 1
  [[ "$(index '.name')" == "run-platform-test" ]] || return 1
  [[ "$(index '.version')" == "4.2" ]] || return 1
  [[ "$(index '.version | tag')" == "!!str" ]] || return 1
  [[ "$(yq '.metadata.labels."kaptain.org/run-kind"' "${CONTENT_DATA}/kaptain-environment-content-data.yaml")" == "run-platform" ]] || return 1
  [[ "$(yq '.metadata.labels."kaptain.org/run-kind"' "${CONTENT_DATA}/kaptain-environment-content-data-1.yaml")" == "run-platform" ]] || return 1

  [[ "$(part 1 '.children[] | select(.name == "run-platform-test") | .kind + " " + .version')" == "app 4.2" ]] || return 1
  [[ "$(part 1 '.children[] | select(.name == "run-env-one") | .kind + " " + .version')" == "app 1.8.0" ]] || return 1
  [[ "$(part 1 '.children[] | select(.name == "run-env-two") | .kind')" == "app" ]] || return 1
  [[ "$(part 1 '.children[] | select(.name == "run-env-two") | has("version")')" == "false" ]] || return 1
  [[ "$(listed kaptain-environment-lineage-data.yaml '.name')" == "run-platform-test-env-lineage-data" ]] || return 1
}

@test "content data: with no contract the name says product or not, and a contract wins over the name" {
  resource product-alpha/configmap.yaml v1 ConfigMap alpha
  lineage beta-product/web bundle 0.9
  resource beta-product/web/service.yaml v1 Service web
  resource plain-dir/configmap.yaml v1 ConfigMap plain
  child odd-product kubernetes-bundle-resources 7.0
  resource odd-product/configmap.yaml v1 ConfigMap odd

  run "$SCRIPT"
  [[ "${status}" -eq 0 ]] || { echo "${output}"; return 1; }

  [[ "$(part 1 '.children[] | select(.name == "product-alpha") | .kind')" == "product" ]] || return 1
  [[ "$(part 1 '.children[] | select(.name == "beta-product") | .kind')" == "product" ]] || return 1
  [[ "$(part 1 '.children[] | select(.name == "beta-product") | .children[0] | .name + " " + .kind + " " + .version')" == "web bundle 0.9" ]] || return 1
  [[ "$(part 1 '.children[] | select(.name == "plain-dir") | .kind')" == "set" ]] || return 1
  [[ "$(part 1 '.children[] | select(.name == "odd-product") | .kind + " " + .version')" == "bundle 7.0" ]] || return 1
  # A bundle is one unit however it arranges itself, lineage data or not
  [[ "$(part 1 '.children[] | select(.name == "odd-product") | has("children")')" == "false" ]] || return 1
}

# =============================================================================
# Enrichment: what is recorded about the kinds the build knows
# =============================================================================

@test "content data: known kinds have their replicas, containers, scaling, schedule and what they create recorded" {
  resource_with apps/deployment.yaml apps/v1 Deployment web << 'EOF'
spec:
  replicas: 3
  template:
    spec:
      initContainers:
        - name: migrate
          image: example.com/migrate:1.0
      containers:
        - name: web
          image: example.com/web:1.0
          resources:
            requests:
              cpu: 1
              memory: 128Mi
            limits:
              cpu:
              memory: 256Mi
        - name: sidecar
          image: example.com/sidecar:2.0
          resources:
            requests:
              cpu:
EOF
  resource_with apps/statefulset.yaml apps/v1 StatefulSet db << 'EOF'
spec:
  replicas: 0
  template:
    spec:
      containers:
        - name: db
          image: example.com/db:9
EOF
  resource_with apps/daemonset.yaml apps/v1 DaemonSet agent << 'EOF'
spec:
  template:
    spec:
      containers:
        - name: agent
          image: example.com/agent:3
EOF
  resource_with apps/job.yaml batch/v1 Job migrate << 'EOF'
spec:
  ttlSecondsAfterFinished: 600
  template:
    spec:
      containers:
        - name: migrate
          image: example.com/migrate:1.0
EOF
  resource_with apps/cronjob.yaml batch/v1 CronJob digest << 'EOF'
spec:
  schedule: "0 6 * * *"
  suspend: false
  jobTemplate:
    spec:
      ttlSecondsAfterFinished: 3600
      template:
        spec:
          containers:
            - name: digest
              image: example.com/digest:4
EOF
  resource_with apps/rollout-own.yaml argoproj.io/v1alpha1 Rollout api << 'EOF'
spec:
  replicas: 2
  template:
    spec:
      containers:
        - name: api
          image: example.com/api:5
EOF
  resource_with apps/rollout-ref.yaml argoproj.io/v1alpha1 Rollout taken << 'EOF'
spec:
  replicas: 4
  workloadRef:
    apiVersion: apps/v1
    kind: Deployment
    name: web
EOF
  resource_with apps/horizontalpodautoscaler.yaml autoscaling/v2 HorizontalPodAutoscaler web << 'EOF'
spec:
  minReplicas: 2
  maxReplicas: 10
  scaleTargetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: web
EOF
  resource_with apps/scaledobject.yaml keda.sh/v1alpha1 ScaledObject api << 'EOF'
spec:
  minReplicaCount: 1
  maxReplicaCount: 8
  scaleTargetRef:
    name: api
EOF
  resource_with apps/envoyproxy-named.yaml gateway.envoyproxy.io/v1alpha1 EnvoyProxy edge << 'EOF'
spec:
  provider:
    type: Kubernetes
    kubernetes:
      envoyDeployment:
        name: edge
        container:
          image: example.com/envoy:1.36
          resources:
            requests:
              cpu: 200m
            limits:
              memory: 512Mi
      envoyHpa:
        name: edge
        minReplicas: 2
        maxReplicas: 6
      envoyPDB:
        name: edge
      envoyService:
        name: edge
        type: ClusterIP
EOF
  resource_with apps/envoyproxy-unnamed.yaml gateway.envoyproxy.io/v1alpha1 EnvoyProxy inner << 'EOF'
spec:
  provider:
    type: Kubernetes
    kubernetes:
      envoyDeployment:
        replicas: 2
EOF
  resource_with apps/pod.yaml v1 Pod loner << 'EOF'
spec:
  containers:
    - name: loner
      image: example.com/loner:1
EOF
  # The same kind name in another group is not the kind the build knows
  resource_with apps/deployment-other-group.yaml example.com/v1 Deployment lookalike << 'EOF'
spec:
  replicas: 9
EOF

  run "$SCRIPT"
  [[ "${status}" -eq 0 ]] || { echo "${output}"; return 1; }

  # Deployment: replicas, and both sorts of container with what each sets
  [[ "$(listed apps/deployment.yaml '.replicas')" -eq 3 ]] || return 1
  [[ "$(listed apps/deployment.yaml '.initContainers | length')" -eq 1 ]] || return 1
  [[ "$(listed apps/deployment.yaml '.initContainers[0] | .name + " " + .image')" == "migrate example.com/migrate:1.0" ]] || return 1
  [[ "$(listed apps/deployment.yaml '[.containers[].name] | join(" ")')" == "web sidecar" ]] || return 1
  [[ "$(listed apps/deployment.yaml '.containers[0].image')" == "example.com/web:1.0" ]] || return 1
  [[ "$(listed apps/deployment.yaml '.containers[0].requests.memory')" == "128Mi" ]] || return 1
  [[ "$(listed apps/deployment.yaml '.containers[0].limits.memory')" == "256Mi" ]] || return 1
  # A quantity is a string however the manifest wrote it
  [[ "$(listed apps/deployment.yaml '.containers[0].requests.cpu')" == "1" ]] || return 1
  [[ "$(listed apps/deployment.yaml '.containers[0].requests.cpu | tag')" == "!!str" ]] || return 1
  # A key with no value sets nothing
  [[ "$(listed apps/deployment.yaml '.containers[0].limits | has("cpu")')" == "false" ]] || return 1
  # A container that sets neither has neither
  [[ "$(listed apps/deployment.yaml '.containers[1] | keys | join(",")')" == "name,image" ]] || return 1

  # Zero replicas is a number that was set, not nothing
  [[ "$(listed apps/statefulset.yaml '.replicas')" -eq 0 ]] || return 1
  [[ "$(listed apps/statefulset.yaml '.containers[0].image')" == "example.com/db:9" ]] || return 1
  [[ "$(listed apps/daemonset.yaml 'has("replicas")')" == "false" ]] || return 1
  [[ "$(listed apps/daemonset.yaml '.containers[0].image')" == "example.com/agent:3" ]] || return 1

  [[ "$(listed apps/job.yaml '.ttlSecondsAfterFinished')" -eq 600 ]] || return 1
  [[ "$(listed apps/job.yaml '.containers[0].name')" == "migrate" ]] || return 1

  [[ "$(listed apps/cronjob.yaml '.schedule')" == "0 6 * * *" ]] || return 1
  [[ "$(listed apps/cronjob.yaml '.suspend')" == "false" ]] || return 1
  [[ "$(listed apps/cronjob.yaml '.suspend | tag')" == "!!bool" ]] || return 1
  [[ "$(listed apps/cronjob.yaml '.ttlSecondsAfterFinished')" -eq 3600 ]] || return 1
  [[ "$(listed apps/cronjob.yaml '.containers[0].image')" == "example.com/digest:4" ]] || return 1

  # A Rollout with its own pods, and one that takes over a Deployment's
  [[ "$(listed apps/rollout-own.yaml '.replicas')" -eq 2 ]] || return 1
  [[ "$(listed apps/rollout-own.yaml '.containers[0].image')" == "example.com/api:5" ]] || return 1
  [[ "$(listed apps/rollout-own.yaml 'has("workloadRef")')" == "false" ]] || return 1
  [[ "$(listed apps/rollout-ref.yaml '.workloadRef | .kind + " " + .apiGroup + " " + .name')" == "Deployment apps web" ]] || return 1
  [[ "$(listed apps/rollout-ref.yaml 'has("containers")')" == "false" ]] || return 1

  # Scaling: the limits, and the target with its group
  [[ "$(listed apps/horizontalpodautoscaler.yaml '(.minReplicas | tostring) + " " + (.maxReplicas | tostring)')" == "2 10" ]] || return 1
  [[ "$(listed apps/horizontalpodautoscaler.yaml '.scaleTarget | .kind + " " + .apiGroup + " " + .name')" == "Deployment apps web" ]] || return 1
  # A target that leaves its kind to a default has neither kind nor group
  [[ "$(listed apps/scaledobject.yaml '(.minReplicas | tostring) + " " + (.maxReplicas | tostring)')" == "1 8" ]] || return 1
  [[ "$(listed apps/scaledobject.yaml '.scaleTarget | keys | join(",")')" == "name" ]] || return 1
  [[ "$(listed apps/scaledobject.yaml '.scaleTarget.name')" == "api" ]] || return 1

  # An EnvoyProxy: what it names is declared, its one container is read, and it
  # carries its own scaling limits
  [[ "$(listed apps/envoyproxy-named.yaml '[.creates[] | .kind + "/" + (.apiGroup // "core") + "/" + .name] | join(" ")')" == "Deployment/apps/edge HorizontalPodAutoscaler/autoscaling/edge PodDisruptionBudget/policy/edge Service/core/edge" ]] || return 1
  [[ "$(listed apps/envoyproxy-named.yaml '.containers | length')" -eq 1 ]] || return 1
  [[ "$(listed apps/envoyproxy-named.yaml '.containers[0] | .name + " " + .image')" == "envoy example.com/envoy:1.36" ]] || return 1
  [[ "$(listed apps/envoyproxy-named.yaml '.containers[0].requests.cpu')" == "200m" ]] || return 1
  [[ "$(listed apps/envoyproxy-named.yaml '.containers[0].limits.memory')" == "512Mi" ]] || return 1
  [[ "$(listed apps/envoyproxy-named.yaml '(.minReplicas | tostring) + " " + (.maxReplicas | tostring)')" == "2 6" ]] || return 1
  # What the cluster would name by itself cannot be declared
  [[ "$(listed apps/envoyproxy-unnamed.yaml 'has("creates")')" == "false" ]] || return 1
  [[ "$(listed apps/envoyproxy-unnamed.yaml '.replicas')" -eq 2 ]] || return 1

  # A kind that is not enriched still has everything every resource has
  [[ "$(listed apps/pod.yaml 'keys | join(",")')" == "kind,name,sourcePath" ]] || return 1
  [[ "$(listed apps/deployment-other-group.yaml 'keys | join(",")')" == "kind,apiGroup,name,sourcePath" ]] || return 1
}

# =============================================================================
# Parts
# =============================================================================

# Six units of much the same size, each a dir with one resource
six_units() {
  local letter
  for letter in a b c d e f; do
    resource "unit-${letter}/configmap.yaml" v1 ConfigMap "config-${letter}"
  done
}

@test "content data: units that do not fit one part go on to the next, whole, and the index names every part in order" {
  six_units
  # Room for the header and about two of the eight units
  export CONTENT_DATA_PART_MAX_BYTES=420

  run "$SCRIPT"
  [[ "${status}" -eq 0 ]] || { echo "${output}"; return 1; }

  local part_count
  part_count=$(index '.parts | length')
  [[ "${part_count}" -ge 3 ]] || return 1

  local number names="" all_units="" part_file
  for ((number = 1; number <= part_count; number++)); do
    part_file="${CONTENT_DATA}/kaptain-environment-content-data-${number}.yaml"
    [[ -f "${part_file}" ]] || return 1
    # Named in the index, in order, by the name the checksum gave it
    [[ "$(index ".parts[$((number - 1))]")" == "$(yq '.metadata.name' "${part_file}")" ]] || return 1
    [[ "$(yq '.metadata.name' "${part_file}")" =~ ^kaptain-environment-content-data-${number}-[a-z2-7]{5}$ ]] || return 1
    [[ "$(part "${number}" '.part')" -eq "${number}" ]] || return 1
    # No part is over the limit, and none is empty
    [[ "$(wc -c < "${WORKSPACE}/part-${number}.yaml")" -le 420 ]] || return 1
    [[ "$(part "${number}" '.children | length')" -ge 1 ]] || return 1
    names="${names}$(yq '.metadata.name' "${part_file}") "
    all_units="${all_units}$(part "${number}" '[.children[].name] | join(" ")') "
  done
  # No part beyond the ones the index names
  [[ ! -e "${CONTENT_DATA}/kaptain-environment-content-data-$((part_count + 1)).yaml" ]] || return 1

  # Every unit is in exactly one part, and they run on in name order
  [[ "${all_units}" == "kaptain-environment-content-data kaptain-environment-lineage-data.yaml unit-a unit-b unit-c unit-d unit-e unit-f " ]] || return 1
  # Every part has its own name
  [[ "$(tr ' ' '\n' <<< "${names}" | grep -c .)" -eq "$(tr ' ' '\n' <<< "${names}" | grep . | sort -u | grep -c .)" ]] || return 1
}

@test "content data: one unit too big for a part fails the build and names it" {
  local number
  for number in 1 2 3 4 5 6 7 8; do
    resource "big-unit/configmap-${number}.yaml" v1 ConfigMap "config-number-${number}"
  done
  export CONTENT_DATA_PART_MAX_BYTES=420

  run "$SCRIPT"
  [[ "${status}" -eq 1 ]] || { echo "${output}"; return 1; }
  assert_output_contains "The unit 'big-unit' alone needs"
  assert_output_contains "more than the 420 one part can hold"
}

@test "content data: a part keeps its name from release to release until what it describes changes" {
  resource_with app/deployment.yaml apps/v1 Deployment app << 'EOF'
spec:
  replicas: 2
EOF
  run "$SCRIPT"
  [[ "${status}" -eq 0 ]] || { echo "${output}"; return 1; }
  local first_name first_index
  first_name=$(index '.parts[0]')
  first_index=$(cat "${CONTENT_DATA}/kaptain-environment-content-data.yaml")

  # A new release of the run with the same content: the index moves on, the
  # part is the one it was
  export VERSION="2.0.0"
  run "$SCRIPT"
  [[ "${status}" -eq 0 ]] || { echo "${output}"; return 1; }
  [[ "$(index '.version')" == "2.0.0" ]] || return 1
  [[ "$(index '.parts[0]')" == "${first_name}" ]] || return 1
  [[ "$(cat "${CONTENT_DATA}/kaptain-environment-content-data.yaml")" != "${first_index}" ]] || return 1

  # The content changes: so does the name
  resource_with app/deployment.yaml apps/v1 Deployment app << 'EOF'
spec:
  replicas: 5
EOF
  run "$SCRIPT"
  [[ "${status}" -eq 0 ]] || { echo "${output}"; return 1; }
  [[ "$(index '.parts[0]')" != "${first_name}" ]] || return 1
}

@test "content data: with a Secret to be named at deploy the parts are left for the deploy to name too" {
  export ENV_CHECKSUM_SECRETS_TIMING="deploy"
  printf '%s' 'ciphertext' > src/secrets/Password.age
  resource_with app/secret.template.yaml v1 Secret app-secret-checksum << 'EOF'
stringData:
  password: ${Password}
EOF
  # Still named at build, and listed by that name
  resource app/configmap.yaml v1 ConfigMap app-configmap-checksum
  six_units
  export CONTENT_DATA_PART_MAX_BYTES=420

  run "$SCRIPT"
  [[ "${status}" -eq 0 ]] || { echo "${output}"; return 1; }
  assert_output_contains "1 Secret(s) get their checksum names at deploy, so the deploy names the parts too."

  # The Secret is listed under the marker the deploy will write its name over
  local found_secret="" number part_count part_file
  part_count=$(index '.parts | length')
  [[ "${part_count}" -ge 3 ]] || return 1
  for ((number = 1; number <= part_count; number++)); do
    part_file="${CONTENT_DATA}/kaptain-environment-content-data-${number}.yaml"
    # Every part keeps its marker, and is as immutable as a named one
    [[ "$(yq '.metadata.name' "${part_file}")" == "kaptain-environment-content-data-${number}-configmap-checksum" ]] || return 1
    [[ "$(yq '.immutable' "${part_file}")" == "true" ]] || return 1
    # The index lists each under the same marker, for the same pass to rewrite
    [[ "$(index ".parts[$((number - 1))]")" == "kaptain-environment-content-data-${number}-configmap-checksum" ]] || return 1
    if grep -q 'name: app-secret-checksum$' "${WORKSPACE}/part-${number}.yaml"; then
      found_secret="${number}"
    fi
  done
  [[ -n "${found_secret}" ]] || return 1
  [[ "$(grep -c 'app-configmap-checksum' "${WORKSPACE}"/part-*.yaml | grep -vc ':0$')" -eq 0 ]] || return 1
}

@test "content data: with checksum timing deploy and no Secret waiting for a name the build names the parts" {
  export ENV_CHECKSUM_SECRETS_TIMING="deploy"
  resource app/configmap.yaml v1 ConfigMap app

  run "$SCRIPT"
  [[ "${status}" -eq 0 ]] || { echo "${output}"; return 1; }
  [[ "$(index '.parts[0]')" =~ ^kaptain-environment-content-data-1-[a-z2-7]{5}$ ]] || return 1
}

@test "content data: what an earlier local run left in the stage dirs is not shipped or listed again" {
  six_units
  export CONTENT_DATA_PART_MAX_BYTES=420
  run "$SCRIPT"
  [[ "${status}" -eq 0 ]] || { echo "${output}"; return 1; }
  [[ "$(index '.parts | length')" -ge 3 ]] || return 1

  # A build from before the record had parts left its one file a stage earlier
  local checksummed="kaptain-out/run-environment/manifests-checksummed"
  resource ../manifests-checksummed/kaptain-environment-content-data.yaml v1 ConfigMap kaptain-environment-content-data
  [[ -f "${checksummed}/kaptain-environment-content-data.yaml" ]] || return 1

  # The same set again with room for it all in one part
  unset CONTENT_DATA_PART_MAX_BYTES
  run "$SCRIPT"
  [[ "${status}" -eq 0 ]] || { echo "${output}"; return 1; }
  [[ "$(index '.parts | length')" -eq 1 ]] || return 1
  [[ ! -e "${checksummed}/kaptain-environment-content-data.yaml" ]] || return 1
  [[ "$(find "${CONTENT_DATA}" -type f | grep -c .)" -eq 2 ]] || return 1
  [[ "$(find "${FINAL}" -maxdepth 1 -name 'kaptain-environment-content-data*.yaml' | grep -c .)" -eq 0 ]] || return 1
  [[ "$(grep -c 'kaptain-environment-content-data-' "${WORKSPACE}/part-1.yaml")" -eq 0 ]] || return 1
}

# =============================================================================
# What the record cannot be made from
# =============================================================================

@test "content data: a manifest with no kind, or no name, fails the build with every one named" {
  resource good/configmap.yaml v1 ConfigMap good
  mkdir -p "${SUBSTITUTED}/bad"
  printf 'apiVersion: v1\nmetadata:\n  name: no-kind\n' > "${SUBSTITUTED}/bad/no-kind.yaml"
  printf 'apiVersion: v1\nkind: ConfigMap\nmetadata:\n  labels: {}\n' > "${SUBSTITUTED}/bad/configmap-no-name.yaml"

  run "$SCRIPT"
  [[ "${status}" -eq 1 ]] || { echo "${output}"; return 1; }
  assert_output_contains "bad/no-kind.yaml: has no kind"
  assert_output_contains "bad/configmap-no-name.yaml: has no metadata.name"
  assert_output_contains "2 file(s) in the final set are not resources the content data can list"
  [[ ! -e "${CONTENT_DATA}/kaptain-environment-content-data.yaml" ]] || return 1
}

@test "content data: a manifest with a value that cannot be read into the record fails the build and says why" {
  resource good/configmap.yaml v1 ConfigMap good
  # Valid YAML, and more than a 64-bit whole number holds
  resource_with app/widget.yaml example.com/v1 Widget big << 'EOF'
spec:
  limit: 12345678901234567890
EOF

  run "$SCRIPT"
  [[ "${status}" -eq 1 ]] || { echo "${output}"; return 1; }
  assert_output_contains "app/widget.yaml: cannot be read: value out of range"
  assert_output_contains "1 manifest(s) in the final set cannot be read"
  [[ ! -e "${CONTENT_DATA}/kaptain-environment-content-data.yaml" ]] || return 1
}

@test "content data: a Secret template that is not valid YAML is still listed, from its lines" {
  printf '%s' 'ciphertext' > src/secrets/Password.age
  mkdir -p "${SUBSTITUTED}/app"
  # A token in a flow mapping is not YAML until it has a value
  cat > "${SUBSTITUTED}/app/secret.template.yaml" << 'EOF'
apiVersion: v1
kind: Secret
metadata:
  name: "app-credentials"
  labels:
    name: not-this-one
stringData: {password: ${Password}}
EOF

  run "$SCRIPT"
  [[ "${status}" -eq 0 ]] || { echo "${output}"; return 1; }
  [[ "$(listed app/secret.template.yaml '.kind + " " + .name')" == "Secret app-credentials" ]] || return 1
  [[ "$(listed app/secret.template.yaml 'has("apiGroup")')" == "false" ]] || return 1
}

@test "content data: a file in the set under one of the record's own names fails the build" {
  resource app/configmap.yaml v1 ConfigMap app
  resource kaptain-environment-content-data-7.yaml v1 ConfigMap squatter
  resource kaptain-environment-content-data/configmap.yaml v1 ConfigMap lodger

  run "$SCRIPT"
  [[ "${status}" -eq 1 ]] || { echo "${output}"; return 1; }
  assert_output_contains "  kaptain-environment-content-data is a name reserved for the content data"
  assert_output_contains "kaptain-environment-content-data-7.yaml is a name reserved for the content data"
  assert_output_contains "2 name(s) at the top of the manifest set are reserved"
}

@test "content data: a document its schema refuses fails the build and says which" {
  resource app/configmap.yaml v1 ConfigMap app
  cat > "${TEST_DIR}/refusing-validator" << 'EOF'
#!/usr/bin/env bash
echo "the validator said no"
exit 1
EOF
  chmod +x "${TEST_DIR}/refusing-validator"
  export SCHEMA_VALIDATION_COMMAND="${TEST_DIR}/refusing-validator"

  run "$SCRIPT"
  [[ "${status}" -eq 1 ]] || { echo "${output}"; return 1; }
  assert_output_contains "The content data part 1 does not validate against"
  assert_output_contains "the validator said no"
  [[ ! -e "${CONTENT_DATA}/kaptain-environment-content-data.yaml" ]] || return 1
}

@test "content data: a missing enrichment file fails the build" {
  resource app/configmap.yaml v1 ConfigMap app
  export MANIFESTS_CONTENT_DATA_KINDS_FILE="not-there-1.0.txt"

  run "$SCRIPT"
  [[ "${status}" -eq 1 ]] || { echo "${output}"; return 1; }
  assert_output_contains "Content data needs a file that is not there:"
  assert_output_contains "content-data-kinds/not-there-1.0.txt"
}
