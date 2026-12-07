#!/usr/bin/env bash
# Test the scripts of the action against repositories made here.
#
# Runs scripts/install.sh for the runner it is on (RUNNER_OS and RUNNER_ARCH
# are set by GitHub Actions; set them to run it elsewhere), then scripts/run.sh
# with the inputs and event values of each case.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export RUNNER_TOOL_CACHE="$work/tool-cache" RUNNER_TEMP="$work"
export GITHUB_PATH="$work/path" GITHUB_OUTPUT="$work/output"
failures=0

# git with a fixed identity, so that the commits can be made anywhere
g() {
  git -c user.name=test -c user.email=test@example.com -c init.defaultBranch=main "$@"
}

w() {
  mkdir -p "$(dirname "$1")"
  printf '%s\n' "$2" >"$1"
}

# install, and a version given by input, checked against its checksums.txt
CLI_VERSION=v0.4.0 # the version the tests are written for
eval "$(sed -n 's/^ *\(CLI_SHA256_[A-Za-z0-9_]*\): *\([0-9a-f]*\)$/export \1=\2/p' "$root/action.yml")"
export CLI_VERSION
INPUT_VERSION='' "$root/scripts/install.sh"
PATH="$(tail -1 "$GITHUB_PATH"):$PATH"
export PATH
INPUT_VERSION=0.3.14 "$root/scripts/install.sh" >/dev/null
case $(tail -1 "$GITHUB_PATH") in
  */changed-objects/v0.3.14/*) echo "ok: install of a version given by input" ;;
  *) echo "FAIL: install of a version given by input"; failures=$((failures + 1)) ;;
esac
changed-objects --version

# The repository: main has three Terraform roots; the pull request deletes
# dev, modifies prod, adds qa and renames a file in stg; main then gets
# sandbox. M is the merge commit GitHub makes for the pull request
repo="$work/repo"
g init -q "$repo"
cd "$repo"
w terraform/modules/vpc/main.tf 'resource "aws_vpc" "this" {}'
w terraform/envs/dev/main.tf 'module "vpc" { source = "../../modules/vpc" }'
w terraform/envs/prod/main.tf 'module "vpc" { source = "../../modules/vpc" }'
w terraform/envs/stg/main.tf 'locals { env = "stg" }
module "vpc" { source = "../../modules/vpc" }'
w charts/app/Chart.yaml 'name: app'
g add -A && g commit -qm init
BASE_SHA=$(g rev-parse HEAD) # pull_request.base.sha when the pull request was opened
g checkout -qb feature
g rm -rq terraform/envs/dev
w terraform/envs/prod/main.tf 'module "vpc" { source = "../../modules/vpc"; cidr = "10.0.0.0/16" }'
w terraform/envs/qa/main.tf 'terraform { backend "s3" {} }'
g mv terraform/envs/stg/main.tf terraform/envs/stg/stg.tf
w charts/app/values.yaml 'replicas: 2'
g add -A && g commit -qm feature
PR_HEAD=$(g rev-parse HEAD)
g checkout -q main
w terraform/envs/sandbox/main.tf 'module "vpc" { source = "../../modules/vpc" }'
g add -A && g commit -qm sandbox
SANDBOX=$(g rev-parse HEAD)
g merge -q --no-ff -m merge "$PR_HEAD"
M=$(g rev-parse HEAD)
g update-ref refs/remotes/origin/main main
g checkout -q --detach "$M"

# run_case NAME EXPECTED_OUTPUT_NAME EXPECTED_VALUE [VAR=VALUE...]
# runs scripts/run.sh with the variables, and compares one output
run_case() {
  local name=$1 key=$2 want=$3
  shift 3
  : >"$GITHUB_OUTPUT"
  if ! env "$@" "$root/scripts/run.sh" >"$work/log" 2>&1; then
    echo "FAIL: $name: the run failed"
    sed 's/^/  /' "$work/log"
    failures=$((failures + 1))
    return
  fi
  local got
  got=$(awk -v k="$key" '
    index($0, k "<<") == 1 { d = substr($0, length(k) + 3); on = 1; next }
    on && $0 == d { exit }
    on { print }
  ' "$GITHUB_OUTPUT")
  if [[ $got == "$want" ]]; then
    echo "ok: $name"
  else
    echo "FAIL: $name: $key is $got, want $want"
    failures=$((failures + 1))
  fi
}

# run_fail NAME MESSAGE [VAR=VALUE...] expects the run to fail with MESSAGE
run_fail() {
  local name=$1 msg=$2
  shift 2
  if env "$@" "$root/scripts/run.sh" >"$work/log" 2>&1; then
    echo "FAIL: $name: the run succeeded"
    failures=$((failures + 1))
  elif grep -qF -- "$msg" "$work/log"; then
    echo "ok: $name"
  else
    echo "FAIL: $name: the output does not say '$msg'"
    sed 's/^/  /' "$work/log"
    failures=$((failures + 1))
  fi
}

pr=(EVENT_NAME=pull_request EVENT_SHA="$M" PR_HEAD_SHA="$PR_HEAD" PR_BASE_SHA="$BASE_SHA")
tf=(INPUT_PATHS=terraform INPUT_ROOT_MARKER='*.tf' INPUT_EXCLUDE='terraform/modules/**')

# The base of a pull request
run_case "pr: merge commit checked out" existing-dirs \
  '["terraform/envs/prod","terraform/envs/qa","terraform/envs/stg"]' "${pr[@]}" "${tf[@]}"
run_case "pr: merge commit checked out, deleted root" deleted-dirs \
  '["terraform/envs/dev"]' "${pr[@]}" "${tf[@]}"
g checkout -q --detach "$PR_HEAD"
run_case "pr: head of the pull request checked out" dirs \
  '["terraform/envs/dev","terraform/envs/prod","terraform/envs/qa","terraform/envs/stg"]' "${pr[@]}" "${tf[@]}"
g checkout -q --detach "$M"
run_case "pr: head input set to the head of the pull request" dirs \
  '["terraform/envs/dev","terraform/envs/prod","terraform/envs/qa","terraform/envs/stg"]' "${pr[@]}" "${tf[@]}" INPUT_HEAD="$PR_HEAD"
run_case "pr: base input wins" dirs \
  '["terraform/envs/dev","terraform/envs/prod","terraform/envs/qa","terraform/envs/sandbox","terraform/envs/stg"]' \
  "${pr[@]}" "${tf[@]}" INPUT_BASE="$SANDBOX" INPUT_HEAD="$PR_HEAD"
# base.sha is only updated when the head of the pull request is pushed, so
# it can be behind the base branch, or ahead of where the branch was cut
g checkout -q --detach "$PR_HEAD"
run_case "pr: stale base.sha" dirs \
  '["terraform/envs/dev","terraform/envs/prod","terraform/envs/qa","terraform/envs/stg"]' \
  EVENT_NAME=pull_request EVENT_SHA="$M" PR_HEAD_SHA="$PR_HEAD" PR_BASE_SHA="$SANDBOX" "${tf[@]}"
g checkout -q --detach "$M"

# Outputs
run_case "type 1: added" added-dirs '["terraform/envs/qa"]' "${pr[@]}" "${tf[@]}"
run_case "type 1: modified" modified-dirs '["terraform/envs/prod","terraform/envs/stg"]' "${pr[@]}" "${tf[@]}"
run_case "type 2: added and modified keep the new path of a rename" files \
  '["terraform/envs/prod/main.tf","terraform/envs/qa/main.tf","terraform/envs/stg/stg.tf"]' \
  "${pr[@]}" INPUT_PATHS=terraform INPUT_GROUP_BY='terraform/envs/*' INPUT_TYPE='added,modified'
run_case "type 2: deleted keeps the old path of a rename" files \
  '["terraform/envs/dev/main.tf","terraform/envs/stg/main.tf"]' \
  "${pr[@]}" INPUT_GROUP_BY='terraform/envs/*' INPUT_TYPE=deleted
run_case "type 2: dirs in json" json \
  "$(changed-objects --base "$M^1" --group-by 'terraform/envs/*' --type deleted)" \
  "${pr[@]}" INPUT_GROUP_BY='terraform/envs/*' INPUT_TYPE=deleted
run_case "type 3: group-by and status" dirs '["charts/app"]' \
  "${pr[@]}" INPUT_GROUP_BY='charts/*' INPUT_TYPE='added,modified' INPUT_STATUS='added,modified'
run_case "newline separated inputs" files '["terraform/envs/qa/main.tf"]' \
  "${pr[@]}" INPUT_PATHS=$'terraform/envs/qa\n\n  charts/none  \n' INPUT_TYPE=$'added\nmodified'
run_case "no changes is an empty array" dirs '[]' "${pr[@]}" INPUT_PATHS=nothing

# Other events
run_case "push to main: the first parent" dirs \
  '["terraform/envs/dev","terraform/envs/prod","terraform/envs/qa","terraform/envs/stg"]' \
  EVENT_NAME=push "${tf[@]}" INPUT_BASE_BRANCH=main
run_case "push: base input" dirs '["terraform/envs/sandbox"]' \
  EVENT_NAME=push "${tf[@]}" INPUT_BASE="$BASE_SHA" INPUT_HEAD="$SANDBOX"
run_case "working-directory" dirs '["terraform/envs/qa"]' \
  EVENT_NAME=push INPUT_WORKING_DIRECTORY="$repo/terraform" INPUT_PATHS=terraform/envs/qa INPUT_BASE_BRANCH=main
cd "$work"
run_case "working-directory from outside the repository" dirs '["terraform/envs/qa"]' \
  EVENT_NAME=pull_request EVENT_SHA="$M" PR_HEAD_SHA="$PR_HEAD" PR_BASE_SHA="$BASE_SHA" \
  INPUT_WORKING_DIRECTORY="$repo" INPUT_PATHS=terraform/envs/qa
cd "$repo"

# Errors
run_fail "merge-base given a commit" "merge-base must be true or false" EVENT_NAME=push INPUT_MERGE_BASE=origin/main
run_fail "both group-by and root-marker" "cannot be used together" \
  EVENT_NAME=push INPUT_GROUP_BY='*' INPUT_ROOT_MARKER='*.tf' INPUT_BASE_BRANCH=main
g checkout -q --detach "$PR_HEAD"
g commit -q --allow-empty -m squash
run_fail "pr: the commit of the event is not the merge of the pull request" "is not the merge commit of this pull request" \
  EVENT_NAME=pull_request EVENT_SHA="$(g rev-parse HEAD)" PR_HEAD_SHA="$PR_HEAD" PR_BASE_SHA="$BASE_SHA"
g checkout -q --detach "$M"
shallow="$work/shallow"
g clone -q --depth 1 "file://$repo" "$shallow" 2>/dev/null
(cd "$shallow" && g checkout -q --detach "$(git -C "$repo" rev-parse HEAD)" 2>/dev/null) || true
cd "$shallow"
run_fail "pr: shallow clone" "check out with fetch-depth: 0" \
  EVENT_NAME=pull_request EVENT_SHA="$(g rev-parse HEAD)" PR_HEAD_SHA="$PR_HEAD" PR_BASE_SHA="$BASE_SHA"
cd "$repo"

if ((failures > 0)); then
  echo "$failures failed"
  exit 1
fi
echo "all passed"
