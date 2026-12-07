#!/usr/bin/env bash
# Run changed-objects with the inputs of the action, and write its outputs.
set -euo pipefail
# The patterns are for changed-objects to match, not for bash to expand
set -f

wd=${INPUT_WORKING_DIRECTORY:-.}
args=()
base=${INPUT_BASE:-}
merge_base=${INPUT_MERGE_BASE:-false}

fail() {
  echo "::error::changed-objects: $*" >&2
  exit 1
}

# lines prints the non-empty lines of $1, trimmed
lines() {
  local line
  while IFS= read -r line || [[ -n $line ]]; do
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [[ -n $line ]] && printf '%s\n' "$line"
  done <<<"$1"
}

case $merge_base in
  true | false) ;;
  *) fail "merge-base must be true or false, not '${merge_base}'; pass the commit as base and set merge-base: true" ;;
esac

# For a pull request, compare with what the pull request changes. When the
# head is the merge commit GitHub made for this run (the default checkout),
# that is its first parent; the run keeps that commit, so a re-run after the
# pull request is merged gives the same result. Otherwise, as with the head
# of the pull request checked out, it is the merge base with the base commit
# of the event
if [[ -z $base && ${EVENT_NAME:-} == pull_request ]]; then
  head=$(git -C "$wd" rev-parse --verify --quiet "${INPUT_HEAD:-HEAD}^{commit}") ||
    fail "'${INPUT_HEAD:-HEAD}' does not resolve to a commit"
  # Read the parents from the commit itself, which a shallow clone has even
  # when it lacks the parents
  parents=()
  while IFS= read -r p; do parents+=("$p"); done < <(git -C "$wd" cat-file commit "$head" | awk '/^$/ { exit } $1 == "parent" { print $2 }')
  if [[ $head == "${EVENT_SHA:-}" && ${#parents[@]} -eq 2 && ${parents[1]} == "${PR_HEAD_SHA:-}" ]]; then
    base=${parents[0]}
    merge_base=false
  elif [[ $head == "${EVENT_SHA:-}" ]]; then
    # The commit of the event but not a merge of the head of the pull
    # request, as for a closed event after a squash or a rebase: base.sha
    # with it would also take in what other pull requests merged since
    fail "${head} is not the merge commit of this pull request (a closed event after a squash or rebase merge?): pass base, or run on the push to the base branch"
  else
    base=${PR_BASE_SHA:?the event has no pull_request.base.sha}
    merge_base=true
  fi
  if ! git -C "$wd" cat-file -e "${base}^{commit}" 2>/dev/null &&
    [[ $(git -C "$wd" rev-parse --is-shallow-repository) == true ]]; then
    fail "${base} is not in the repository, because the clone is shallow: check out with fetch-depth: 0"
  fi
  echo "Comparing with ${base}$([[ $merge_base == true ]] && echo ', through the merge base')"
fi

[[ -n ${INPUT_WORKING_DIRECTORY:-} ]] && args+=(-C "$INPUT_WORKING_DIRECTORY")
[[ -n $base ]] && args+=(--base "$base")
[[ $merge_base == true ]] && args+=(--merge-base)
[[ -n ${INPUT_HEAD:-} ]] && args+=(--head "$INPUT_HEAD")
[[ -n ${INPUT_BASE_BRANCH:-} ]] && args+=(--base-branch "$INPUT_BASE_BRANCH")
if [[ ${INPUT_DEBUG:-false} == true || ${RUNNER_DEBUG:-} == 1 ]]; then
  args+=(--debug)
fi
while IFS= read -r v; do args+=(--type "$v"); done < <(lines "${INPUT_TYPE:-}")
while IFS= read -r v; do args+=(--exclude "$v"); done < <(lines "${INPUT_EXCLUDE:-}")
while IFS= read -r v; do args+=(--group-by "$v"); done < <(lines "${INPUT_GROUP_BY:-}")
while IFS= read -r v; do args+=(--root-marker "$v"); done < <(lines "${INPUT_ROOT_MARKER:-}")
while IFS= read -r v; do args+=(--status "$v"); done < <(lines "${INPUT_STATUS:-}")
paths=()
while IFS= read -r v; do paths+=("$v"); done < <(lines "${INPUT_PATHS:-}")
# "${paths[@]}" alone fails with set -u on bash 3.2 when it is empty
args+=(-- ${paths[@]+"${paths[@]}"})

echo "changed-objects ${args[*]}"
json=$(changed-objects "${args[@]}")

# output writes one output, under a delimiter no value can contain
output() {
  local delim
  delim="EOF_$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
  printf '%s<<%s\n%s\n%s\n' "$1" "$delim" "$2" "$delim" >>"${GITHUB_OUTPUT:?}"
}
paths_of() {
  jq -c "[.dirs[] | select($1) | .path]" <<<"$json"
}

output json "$json"
output dirs "$(paths_of true)"
output existing-dirs "$(paths_of '.status == "added" or .status == "modified"')"
output added-dirs "$(paths_of '.status == "added"')"
output modified-dirs "$(paths_of '.status == "modified"')"
output deleted-dirs "$(paths_of '.status == "deleted"')"
output files "$(jq -c '[.files[].path]' <<<"$json")"
jq . <<<"$json"
