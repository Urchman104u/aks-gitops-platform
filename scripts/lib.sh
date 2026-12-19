#!/usr/bin/env bash
# Shared helpers for the scripts in this folder. Source it, do not run it.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENVIRONMENT="${ENVIRONMENT:-dev}"
TF_DIR="${REPO_ROOT}/terraform/environments/${ENVIRONMENT}"
export REPO_ROOT ENVIRONMENT TF_DIR

log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mWARN:\033[0m %s\n' "$*" >&2; }
die() {
  printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2
  exit 1
}

require() {
  local tool
  for tool in "$@"; do
    command -v "$tool" >/dev/null 2>&1 || die "'${tool}' is required but not installed."
  done
}

# tf_output <name>  -> raw string output from the environment's state
tf_output() {
  terraform -chdir="$TF_DIR" output -raw "$1"
}
