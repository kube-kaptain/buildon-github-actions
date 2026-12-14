#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Kaptain contributors (Fred Cooke)
#
# kaptainpm-bool.bash - Boolean reads from KaptainPM files
#
# A raw yq read, deliberately NOT `yq '.path // default'`: yq's // operator
# treats an explicit false as absent and would clobber it with the default.
# Anything that is not literally true/false (absent reads as "null") yields
# the default - the schema owns rejecting genuinely invalid values.
#
# YAML booleans may be written True, TRUE, False or FALSE, and yq -r prints
# them exactly as written, so every read goes through kaptainpm_value, which
# prints a boolean in lowercase and anything else as plain yq -r would.
#
# Requires: yq

# Usage: kaptainpm_value <file> <yaml.path>
kaptainpm_value() {
  yq -r ".${2} | select(tag == \"!!bool\") |= (. | to_json)" "${1}"
}

# The same read as kaptainpm_value, for many paths in one yq run instead of a
# run each. Prints one value per path, in the order given, each followed by a
# NUL, so a value of several lines is still one value.
#
# A value keeps the trailing newlines that command substitution strips from
# kaptainpm_value's (yq ends a block scalar and a lowercased boolean with
# one): strip them to get the same text.
#
# Each path's results are collected and the first taken, so a path always
# gives exactly one value and the values cannot slip out of step with the
# paths. A path through something that is not a map gives yq nothing at all,
# where kaptainpm_value prints an empty line: here it gives null, and both
# mean absent.
#
# Usage: kaptainpm_values <file> <yaml.path>...
kaptainpm_values() {
  local file="${1}" expression="" path
  shift
  for path in "$@"; do
    expression="${expression:+${expression}, }([.${path} | select(tag == \"!!bool\") |= (. | to_json)] | .[0])"
  done
  yq -r -0 "${expression}" "${file}"
}

# Usage: kaptainpm_bool <file> <yaml.path> <default>
kaptainpm_bool() {
  local value
  value=$(kaptainpm_value "${1}" "${2}")
  case "${value}" in
    true|false) printf '%s' "${value}" ;;
    *) printf '%s' "${3}" ;;
  esac
}
