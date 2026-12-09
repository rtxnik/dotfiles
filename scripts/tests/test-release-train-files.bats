#!/usr/bin/env bats
# The release train's files describe and release the repository: VERSION,
# CHANGELOG.md, the change notes and the release scripts. chezmoi puts none
# of them into a home folder, on any host. Needs chezmoi; skipped without it.

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

setup() {
  command -v chezmoi >/dev/null 2>&1 || skip "chezmoi not on PATH"
}

# cz <host> <chezmoi args...> : chezmoi on this repository with that host's
# data, kept away from the real home, config, state and cache.
cz() {
  local host="$1"
  shift
  printf 'data:\n  host: "%s"\n' "$host" > "${BATS_TEST_TMPDIR}/chezmoi.yaml"
  XDG_CACHE_HOME="${BATS_TEST_TMPDIR}/cache" chezmoi --source "$REPO_ROOT" \
    --destination "${BATS_TEST_TMPDIR}/home" \
    --config "${BATS_TEST_TMPDIR}/chezmoi.yaml" \
    --persistent-state "${BATS_TEST_TMPDIR}/state.boltdb" --no-tty "$@"
}

@test "no host gets the release train's files" {
  for host in macos linux-other devpod ios; do
    managed="$(cz "$host" managed --include files,dirs --exclude externals)"
    [ -n "$managed" ]
    if grep -Ex 'VERSION|CHANGELOG\.md|changes(/.*)?|scripts/(notes|release)\.sh' <<<"$managed"; then
      echo "host $host gets the files above"
      return 1
    fi
  done
}
