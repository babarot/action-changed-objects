action-changed-objects
======================

[![Test](https://github.com/babarot/action-changed-objects/actions/workflows/test.yaml/badge.svg)](https://github.com/babarot/action-changed-objects/actions/workflows/test.yaml)

A GitHub Action that runs [changed-objects](https://github.com/babarot/changed-objects): it lists the files a pull request or a push changes, and the directories they are in, and gives them as outputs a matrix can take directly.

Read the [changed-objects README](https://github.com/babarot/changed-objects#readme) for how paths are filtered and grouped, and how the status of a directory is decided.

## Usage

Check out with full history, then run the action:

```yaml
- uses: actions/checkout@v6
  with:
    fetch-depth: 0
- uses: babarot/action-changed-objects@v0.4.0
  id: changed
  with:
    paths: terraform
    root-marker: '*.tf'
    exclude: terraform/modules/**
```

It is a composite action: it downloads changed-objects for the runner, checks its SHA-256, and runs it. It runs on Linux and macOS runners, x86_64 and arm64, and needs `git` and `jq`, which GitHub's runners have.

### Plan the Terraform roots a pull request touches, and destroy the deleted ones

```yaml
jobs:
  changed:
    runs-on: ubuntu-latest
    outputs:
      existing: ${{ steps.changed.outputs.existing-dirs }}
      deleted: ${{ steps.changed.outputs.deleted-dirs }}
    steps:
      - uses: actions/checkout@v6
        with:
          fetch-depth: 0
      - uses: babarot/action-changed-objects@v0.4.0
        id: changed
        with:
          paths: terraform
          root-marker: '*.tf'
          exclude: |
            terraform/modules/**
            terraform/**/*.md

  plan:
    needs: changed
    if: needs.changed.outputs.existing != '[]'
    strategy:
      matrix:
        dir: ${{ fromJSON(needs.changed.outputs.existing) }}
    runs-on: ubuntu-latest
    steps:
      # Pass the path through env: a pull request chooses it, so it must not
      # become part of the script
      - env:
          DIR: ${{ matrix.dir }}
        run: echo "terraform plan in $DIR"

  destroy:
    needs: changed
    if: needs.changed.outputs.deleted != '[]'
    strategy:
      matrix:
        dir: ${{ fromJSON(needs.changed.outputs.deleted) }}
    runs-on: ubuntu-latest
    steps:
      - env:
          DIR: ${{ matrix.dir }}
        run: echo "terraform destroy for $DIR, from the base commit"
```

A root whose directory or last `.tf` file the pull request deletes is in `deleted-dirs`; one that only loses a subdirectory is still in `existing-dirs`.

### Apply and delete the files of each directory

```yaml
- uses: babarot/action-changed-objects@v0.4.0
  id: apply
  with:
    group-by: kubernetes/*/*
    type: added,modified
- uses: babarot/action-changed-objects@v0.4.0
  id: delete
  with:
    group-by: kubernetes/*/*
    type: deleted
```

`fromJSON(steps.apply.outputs.json).dirs` is a list of `{path, status, files: [{path, type}]}`. A renamed file has its new path in `apply`, and its old path in `delete`. To pass the list to another action's input, turn it back into a string: `${{ toJSON(fromJSON(steps.apply.outputs.json).dirs) }}`.

### List the charts a pull request changes

```yaml
- uses: babarot/action-changed-objects@v0.4.0
  id: changed
  with:
    group-by: charts/*
    type: added,modified
    status: added,modified
# matrix: ${{ fromJSON(steps.changed.outputs.dirs) }}
```

### Pushes

On a push to the default branch, it compares the pushed commit with its first parent; for a merge commit, that is what the pull request brought in. To see every commit of a push that brought in several, pass the commit before the push:

```yaml
- uses: babarot/action-changed-objects@v0.4.0
  with:
    base: ${{ github.event.before }}
```

`github.event.before` is all zeros for the push that creates a branch, and the action then fails; leave `base` empty for those.

## Which commits it compares

For a `pull_request` event with no `base`, the action decides the base from the commit it compares:

- When that is the merge commit GitHub made for the run (the default checkout), the base is its first parent. The result is what the pull request changes, and stays the same when the run is re-run after the pull request is merged.
- Otherwise, as when the head of the pull request is checked out (`ref: ${{ github.event.pull_request.head.sha }}`), the base is the merge base of `pull_request.base.sha` and that commit.

For `pull_request_target` and any other event, it leaves the base to changed-objects: the merge base with `origin/<base-branch>` on a branch, and the first parent on the base branch itself. `pull_request_target` checks out the base branch, so pass `head` and `base` to compare a pull request there.

A shallow clone lacks the commits to compare with, and the run fails: check out with `fetch-depth: 0`.

For a `closed` event, GitHub gives the commit that landed on the base branch. After a merge commit, the action compares as above; after a squash or a rebase, it cannot tell what the pull request changed and fails. Pass `base`, or run on the push to the base branch instead.

## Inputs

Each input passes one flag of changed-objects. Inputs that take several values take one per line; `type` and `status` also take commas.

| Input | Flag | Default |
|---|---|---|
| `paths` | `PATH...` | Every path |
| `base` | `--base` | For `pull_request`, decided as above; otherwise none |
| `merge-base` | `--merge-base` | `false` |
| `head` | `--head` | `HEAD` |
| `base-branch` | `--base-branch` | The default branch of the repository |
| `type` | `--type` | Every type: `added`, `modified`, `deleted`, `renamed` |
| `exclude` | `--exclude` | None |
| `group-by` | `--group-by` | None |
| `root-marker` | `--root-marker` | None |
| `status` | `--status` | Every status: `added`, `modified`, `deleted` |
| `working-directory` | `-C` | The workspace |
| `debug` | `--debug` | `false`, and `true` when the job is re-run with debug logging |
| `version` | | The version of changed-objects this action is released with. Another version is checked against the checksums of its release |
| `setup-only` | | `false`. With `true`, only installs changed-objects and adds it to `PATH` |

With `type`, the new path of a rename counts as added and the old path as deleted, so `added,modified` keeps the new path. Only `renamed` keeps both.

## Outputs

Every output is one line of JSON. The lists are of paths, and `[]` when empty.

| Output | Content |
|---|---|
| `json` | The whole output of changed-objects |
| `dirs` | Every directory |
| `existing-dirs` | The directories that are `added` or `modified` |
| `added-dirs` | The `added` directories |
| `modified-dirs` | The `modified` directories |
| `deleted-dirs` | The `deleted` directories |
| `files` | The files that passed the filters |

With `setup-only: true`, there are no outputs.

## Migrating from v0.1

v0.4 is a composite action with new inputs and outputs, and uses changed-objects v0.4, whose output changed too.

| v0.1 | v0.4 |
|---|---|
| `added`, `modified`, `deleted` | `type: added,modified`. Leave `type` out for all three, or none |
| `directories` (space separated) | `paths` (one per line) |
| `ignore` | `exclude`, which also drops the paths below a matching directory |
| `group_by`, `root_marker` | `group-by`, `root-marker`, which cannot be used together |
| `dir_exist: true` / `false` | `status: added,modified` / `status: deleted`, or the outputs `existing-dirs` / `deleted-dirs` |
| `merge_base: origin/main` | Not needed: pull requests and branches are compared with the merge base. `merge-base` is now `true` or `false`, and needs `base` |
| `merge_base: <sha>` | Not needed for pull requests. Otherwise `base: <sha>` with `merge-base: true` |
| `default_branch` | `base-branch` |
| `LOG` in `env` | `debug: true`, or re-run the job with debug logging |
| Output `changes` | `json`, or the lists of paths in `dirs`, `existing-dirs` and the others |

## Development

`test/test.sh` makes repositories with the cases a pull request can be in, and runs the scripts on them. Run it with the runner's `RUNNER_OS` and `RUNNER_ARCH`:

```console
$ RUNNER_OS=macOS RUNNER_ARCH=ARM64 test/test.sh
```

For each release of changed-objects, point `action.yml` at it, then release this action with the same version:

```console
$ scripts/bump-cli.sh v0.4.1
```

## License

[MIT](https://babarot.mit-license.org/)
