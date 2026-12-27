#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Tests for src/scripts/vendor/github/check-run, against a gh that keeps its
# check runs in a file and can be told to fail.

bats_require_minimum_version 1.5.0

load helpers

CHECK_RUN="$PROJECT_ROOT/src/scripts/vendor/github/check-run"
STAGE_NAME="Build & Publish → Stage"

setup() {
  TEST_DIR=$(create_test_dir "check-run")
  export CHECK_RUN
  export RUNNER_TEMP="${TEST_DIR}/runner-temp"
  export GITHUB_OUTPUT="${TEST_DIR}/output"
  export GITHUB_REPOSITORY="example/project"
  export GITHUB_RUN_ID="77"
  export GITHUB_RUN_ATTEMPT="1"
  export CHECK_HEAD_SHA="abc123"
  export GH_STATE="${TEST_DIR}/gh"
  mkdir -p "${RUNNER_TEMP}" "${GH_STATE}" "${TEST_DIR}/bin"
  echo '{"check_runs": []}' > "${GH_STATE}/runs.json"
  write_mock_gh
  export PATH="${TEST_DIR}/bin:${PATH}"
  unset CHECK_NAME CHECK_RUN_ID CHECK_START_GRACE_SECONDS CHECK_START_WAIT_SECONDS
}

teardown() {
  dump_bats_result
  :
}

# A gh that answers the three calls check-run makes. Files in GH_STATE steer
# it:
#   post-failures  how many creates still fail
#   post-error     what a failing create says (default: connection refused)
#   post-lands     a failing create is recorded all the same: its answer is lost
#   post-delay     seconds a create takes
#   get-failures   how many listings still fail
#   patch-404s     how many updates still answer 404
#   patch-error    what every update fails with
# Every call is logged to GH_STATE/calls, one line each.
write_mock_gh() {
  cat > "${TEST_DIR}/bin/gh" <<'EOF'
#!/usr/bin/env bash
state="${GH_STATE:?}"
method="GET"
path=""
fields=""
name=""
external_id=""
status=""
conclusion=""
while [[ "$#" -gt 0 ]]; do
  case "$1" in
    api) ;;
    --method) method="$2"; shift ;;
    -H) shift ;;
    -f)
      fields="${fields} $2"
      case "$2" in
        name=*|check_name=*) name="${2#*=}" ;;
        external_id=*) external_id="${2#*=}" ;;
        status=*) status="${2#*=}" ;;
        conclusion=*) conclusion="${2#*=}" ;;
      esac
      shift
      ;;
    /*) path="$1" ;;
  esac
  shift
done
echo "${method} ${path}${fields}" >> "${state}/calls"

take_one() {
  local file="${state}/$1"
  local left
  left=$(cat "${file}" 2> /dev/null || echo 0)
  if [[ "${left}" -gt 0 ]]; then
    echo $((left - 1)) > "${file}"
    return 0
  fi
  return 1
}

record_run() {
  local id
  id=$(( $(jq '.check_runs | length' "${state}/runs.json") + 1000 ))
  jq --argjson id "${id}" --arg name "${name}" --arg external_id "${external_id}" \
    --arg status "${status}" --arg conclusion "${conclusion}" \
    '.check_runs += [{id: $id, name: $name, external_id: $external_id, status: $status, conclusion: $conclusion}]' \
    "${state}/runs.json" > "${state}/runs.json.new"
  mv "${state}/runs.json.new" "${state}/runs.json"
  echo "${id}"
}

case "${method}" in
  POST)
    if [[ -f "${state}/post-delay" ]]; then
      sleep "$(cat "${state}/post-delay")"
    fi
    if take_one post-failures; then
      if [[ -f "${state}/post-lands" ]]; then
        record_run > /dev/null
      fi
      if [[ -f "${state}/post-error" ]]; then
        cat "${state}/post-error" >&2
      else
        echo 'Post "https://api.github.com/repos/example/project/check-runs": dial tcp: connect: connection refused' >&2
      fi
      exit 1
    fi
    echo "{\"id\": $(record_run)}"
    ;;
  GET)
    if take_one get-failures; then
      echo 'Get "https://api.github.com/repos/example/project/commits/abc123/check-runs": dial tcp: connect: connection refused' >&2
      exit 1
    fi
    jq --arg name "${name}" '{check_runs: [.check_runs[] | select(.name == $name)]}' "${state}/runs.json"
    ;;
  PATCH)
    if take_one patch-404s; then
      echo "gh: Not Found (HTTP 404)" >&2
      exit 1
    fi
    if [[ -f "${state}/patch-error" ]]; then
      cat "${state}/patch-error" >&2
      exit 1
    fi
    jq --argjson id "${path##*/}" --arg conclusion "${conclusion}" \
      '(.check_runs[] | select(.id == $id)) |= (.status = "completed" | .conclusion = $conclusion)' \
      "${state}/runs.json" > "${state}/runs.json.new"
    mv "${state}/runs.json.new" "${state}/runs.json"
    ;;
esac
EOF
  chmod +x "${TEST_DIR}/bin/gh"
}

# Runs the start step for the stage and notes the directory it put out.
# File descriptor 3 is closed so bats does not wait for the held-back start.
start_stage() {
  export CHECK_START_GRACE_SECONDS="$1"
  ACTION=start CHECK_NAME="${STAGE_NAME}" run bash -c '"${CHECK_RUN}" 3>&-'
  [ "${status}" -eq 0 ]
  STAGE_DIR=$(sed -n 's/^check-run-id=//p' "${GITHUB_OUTPUT}" | tail -1)
  [ -d "${STAGE_DIR}" ]
}

end_stage() {
  ACTION="$1" CHECK_RUN_ID="${STAGE_DIR}" run bash -c '"${CHECK_RUN}" 3>&-'
}

# Up to ten seconds for a path to appear
wait_for() {
  local path="$1"
  local tries=0
  while [ ! -e "${path}" ] && [ "${tries}" -lt 200 ]; do
    sleep 0.05
    tries=$((tries + 1))
  done
  [ -e "${path}" ]
}

call_count() {
  if [ -f "${GH_STATE}/calls" ]; then
    wc -l < "${GH_STATE}/calls" | tr -d ' '
  else
    echo 0
  fi
}

# The method of every call so far, in order, on one line
call_methods() {
  cut -d' ' -f1 "${GH_STATE}/calls" | tr '\n' ' ' | sed 's/ $//'
}

last_output_id() {
  sed -n 's/^check-run-id=//p' "${GITHUB_OUTPUT}" | tail -1
}

# =============================================================================
# start
# =============================================================================

@test "start puts out a directory for the stage and returns before anything is sent" {
  start_stage 2

  [ "$(dirname "${STAGE_DIR}")" = "${RUNNER_TEMP}/kaptain-check-runs" ]
  [ "$(cat "${STAGE_DIR}/name")" = "${STAGE_NAME}" ]
  grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' "${STAGE_DIR}/started-at"
  [ "$(call_count)" -eq 0 ]
  assert_output_contains "Check run start held back for 2s: ${STAGE_NAME}"
}

@test "start names the directory for when the stage started" {
  start_stage 2

  basename "${STAGE_DIR}" | grep -Eq '^[0-9]{8}T[0-9]{6}(\.[0-9]{3})?Z-[0-9]+$'
}

@test "start fails without a check name" {
  ACTION=start run "${CHECK_RUN}"

  [ "${status}" -ne 0 ]
  assert_output_contains "CHECK_NAME is required for start"
}

# =============================================================================
# end step inside the grace: one call
# =============================================================================

@test "pass inside the grace creates the check run completed in one call" {
  start_stage 2

  end_stage pass

  [ "${status}" -eq 0 ]
  [ "$(call_methods)" = "POST" ]
  grep -q "status=completed" "${GH_STATE}/calls"
  grep -q "conclusion=success" "${GH_STATE}/calls"
  grep -q "name=${STAGE_NAME}" "${GH_STATE}/calls"
  grep -q "head_sha=abc123" "${GH_STATE}/calls"
  grep -q "started_at=$(cat "${STAGE_DIR}/started-at")" "${GH_STATE}/calls"
  [ "$(last_output_id)" = "1000" ]
  assert_output_contains "Created check run: ${STAGE_NAME} (ID: 1000), completed with conclusion: success"
}

@test "fail inside the grace creates the check run as failed" {
  start_stage 2

  end_stage fail

  [ "${status}" -eq 0 ]
  [ "$(call_methods)" = "POST" ]
  grep -q "conclusion=failure" "${GH_STATE}/calls"
}

@test "skip inside the grace creates the check run as skipped" {
  start_stage 2

  end_stage skip

  [ "${status}" -eq 0 ]
  [ "$(call_methods)" = "POST" ]
  grep -q "conclusion=skipped" "${GH_STATE}/calls"
}

@test "a start the end step cancelled is never sent" {
  start_stage 1
  end_stage pass
  [ "${status}" -eq 0 ]

  sleep 1.5

  [ "$(call_count)" -eq 1 ]
  [ ! -e "${STAGE_DIR}/status" ]
}

@test "one call that fails is retried" {
  echo 1 > "${GH_STATE}/post-failures"
  start_stage 5

  end_stage pass

  [ "${status}" -eq 0 ]
  [ "$(call_methods)" = "POST GET POST" ]
  assert_output_contains "Could not start check run: ${STAGE_NAME} (attempt 1 of 5), retrying in 1s"
  [ "$(last_output_id)" = "1000" ]
}

# =============================================================================
# end step after the grace: the start was sent
# =============================================================================

@test "pass after the grace completes the check run the start created" {
  start_stage 0
  wait_for "${STAGE_DIR}/status"

  end_stage pass

  [ "${status}" -eq 0 ]
  [ "$(call_methods)" = "POST PATCH" ]
  grep -q "^POST .*status=in_progress" "${GH_STATE}/calls"
  grep -q "^PATCH /repos/example/project/check-runs/1000 .*conclusion=success" "${GH_STATE}/calls"
  [ "$(last_output_id)" = "1000" ]
  assert_output_contains "Started check run: ${STAGE_NAME} (ID: 1000)"
  assert_output_contains "Completed check run (ID: 1000) with conclusion: success"
}

@test "fail after the grace completes the check run as failed" {
  start_stage 0
  wait_for "${STAGE_DIR}/status"

  end_stage fail

  [ "${status}" -eq 0 ]
  grep -q "^PATCH .*conclusion=failure" "${GH_STATE}/calls"
}

@test "end step waits for a start that has not been answered yet" {
  echo 1 > "${GH_STATE}/post-delay"
  start_stage 0
  wait_for "${STAGE_DIR}/claimed"

  end_stage pass

  [ "${status}" -eq 0 ]
  [ "$(call_methods)" = "POST PATCH" ]
  assert_output_contains "Completed check run (ID: 1000) with conclusion: success"
}

@test "end step gives up on a start that is never answered" {
  echo 3 > "${GH_STATE}/post-delay"
  export CHECK_START_WAIT_SECONDS=1
  start_stage 0
  wait_for "${STAGE_DIR}/claimed"

  end_stage pass

  [ "${status}" -ne 0 ]
  assert_output_contains "Check run start not answered in 1s: ${STAGE_NAME}"
  [ "$(call_methods)" = "POST" ]
}

# =============================================================================
# a start that fails
# =============================================================================

@test "start GitHub refuses is not retried and the end step reports it" {
  echo 9 > "${GH_STATE}/post-failures"
  echo "gh: Validation Failed (HTTP 422)" > "${GH_STATE}/post-error"
  start_stage 0
  wait_for "${STAGE_DIR}/status"
  [ "$(cat "${STAGE_DIR}/status")" = "failed" ]

  end_stage pass

  [ "${status}" -ne 0 ]
  [ "$(call_methods)" = "POST" ]
  assert_output_contains "gh: Validation Failed (HTTP 422)"
  assert_output_contains "Could not start check run: ${STAGE_NAME}"
  assert_output_contains "No check run to complete with conclusion: success"
}

@test "start that fails is retried, and its retries show in the end step" {
  echo 1 > "${GH_STATE}/post-failures"
  start_stage 0
  wait_for "${STAGE_DIR}/status"

  end_stage pass

  [ "${status}" -eq 0 ]
  [ "$(call_methods)" = "POST GET POST PATCH" ]
  assert_output_contains "connection refused"
  assert_output_contains "Could not start check run: ${STAGE_NAME} (attempt 1 of 5), retrying in 1s"
  [ "$(jq '.check_runs | length' "${GH_STATE}/runs.json")" -eq 1 ]
}

@test "start whose answer was lost is found and not sent again" {
  echo 1 > "${GH_STATE}/post-failures"
  touch "${GH_STATE}/post-lands"
  start_stage 0
  wait_for "${STAGE_DIR}/status"

  end_stage pass

  [ "${status}" -eq 0 ]
  [ "$(call_methods)" = "POST GET PATCH" ]
  assert_output_contains "Check run ${STAGE_NAME} (ID: 1000) found after its answer was lost"
  [ "$(jq '.check_runs | length' "${GH_STATE}/runs.json")" -eq 1 ]
  [ "$(jq -r '.check_runs[0].conclusion' "${GH_STATE}/runs.json")" = "success" ]
}

@test "start is not sent again while the check runs cannot be listed" {
  echo 1 > "${GH_STATE}/post-failures"
  echo 1 > "${GH_STATE}/get-failures"
  start_stage 0
  wait_for "${STAGE_DIR}/status"

  [ "$(cat "${STAGE_DIR}/status")" = "started" ]
  [ "$(call_methods)" = "POST GET GET POST" ]
}

# =============================================================================
# completion
# =============================================================================

@test "completion answered 404 is retried" {
  echo 1 > "${GH_STATE}/patch-404s"
  start_stage 0
  wait_for "${STAGE_DIR}/status"

  end_stage pass

  [ "${status}" -eq 0 ]
  [ "$(call_methods)" = "POST PATCH PATCH" ]
  assert_output_contains "Check run 1000 not found yet (attempt 1 of 5), retrying in 1s"
}

@test "completion that fails any other way fails at once" {
  echo "gh: Server Error (HTTP 500)" > "${GH_STATE}/patch-error"
  start_stage 0
  wait_for "${STAGE_DIR}/status"

  end_stage pass

  [ "${status}" -ne 0 ]
  [ "$(call_methods)" = "POST PATCH" ]
  assert_output_contains "gh: Server Error (HTTP 500)"
  assert_output_contains "Could not complete check run (ID: 1000) with conclusion: success"
}

# =============================================================================
# bad input
# =============================================================================

@test "end step fails when it is given no check run directory" {
  ACTION=pass CHECK_RUN_ID="${TEST_DIR}/nowhere" run "${CHECK_RUN}"

  [ "${status}" -ne 0 ]
  assert_output_contains "No check run directory at '${TEST_DIR}/nowhere'"
  [ "$(call_count)" -eq 0 ]
}

@test "unknown action fails" {
  ACTION=restart run "${CHECK_RUN}"

  [ "${status}" -ne 0 ]
  assert_output_contains "Unknown action: restart (expected: start, pass, fail, skip)"
}
