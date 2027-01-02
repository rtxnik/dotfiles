#!/usr/bin/env bats

setup() {
    root="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    export HOME="$BATS_TEST_TMPDIR/home"
    mkdir -p "$HOME" "$BATS_TEST_TMPDIR/bin"
    export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
}

@test "setup applies with an installed chezmoi and initializes a missing source" {
    cat > "$BATS_TEST_TMPDIR/bin/chezmoi" <<'STUB'
#!/bin/sh
case "$1" in
    source-path) echo "$HOME/source" ;;
    *) echo "$*" >> "$HOME/calls" ;;
esac
STUB
    printf '#!/bin/sh\nexit 0\n' > "$BATS_TEST_TMPDIR/bin/sudo"
    chmod +x "$BATS_TEST_TMPDIR/bin/"*
    bash "$root/setup"
    mkdir -p "$HOME/source/.git"
    bash "$root/setup"
    [ "$(cat "$HOME/calls")" = $'init --apply --branch stable git@github.com:rtxnik/dotfiles.git\napply' ]
}

@test "a failed PATH mise install is retried on the next chezmoi apply" {
    command -v chezmoi >/dev/null || skip "requires chezmoi"
    local src="$BATS_TEST_TMPDIR/source"
    mkdir -p "$src/.chezmoiscripts" "$src/dot_config/mise"
    cp "$root/.chezmoiscripts/run_onchange_after_install_packages.sh.tmpl" "$src/.chezmoiscripts/"
    touch "$src/dot_config/mise/config.toml"
    printf '{}\n' > "$BATS_TEST_TMPDIR/config.yaml"
    cat > "$BATS_TEST_TMPDIR/bin/mise" <<'STUB'
#!/bin/sh
if [ "$1" = install ]; then
    echo install >> "$HOME/calls"
    [ -f "$HOME/ready" ]
fi
STUB
    # On Arch the script asks pacman for libatomic: here it is installed already.
    printf '#!/bin/sh\n[ "$1" = -Qq ]\n' > "$BATS_TEST_TMPDIR/bin/pacman"
    chmod +x "$BATS_TEST_TMPDIR/bin/mise" "$BATS_TEST_TMPDIR/bin/pacman"
    local args=(--source "$src" --destination "$HOME" --config "$BATS_TEST_TMPDIR/config.yaml"
        --persistent-state "$BATS_TEST_TMPDIR/state" --no-tty apply)
    run chezmoi "${args[@]}"
    [ "$status" -ne 0 ]
    touch "$HOME/ready"
    chezmoi "${args[@]}"
    chezmoi "${args[@]}"
    [ "$(cat "$HOME/calls")" = $'install\ninstall' ]
}

@test "ZkNew keeps a note title as a single literal argument" {
    command -v nvim >/dev/null || skip "requires Neovim"
    cat > "$BATS_TEST_TMPDIR/bin/zk" <<'STUB'
#!/bin/sh
printf '%s\n' "$#" "$@" > "$HOME/calls"
printf 'New note created: %s\n' "$HOME/note.md"
STUB
    chmod +x "$BATS_TEST_TMPDIR/bin/zk"
    cd "$root"
    nvim --headless -u NONE -i NONE -n +'luafile dot_config/nvim/lua/config/zettelkasten.lua' \
        +'lua vim.api.nvim_set_current_line("[[Budget $HOME 2026]]"); vim.bo.modified = false' \
        +ZkNew +qa!
    [ "$(cat "$HOME/calls")" = $'3\nnew\n--vim\nBudget $HOME 2026' ]
}

@test "a partial bootstrap download fails before any installer runs" {
    local isolated="$BATS_TEST_TMPDIR/installer-bin"
    mkdir "$isolated"
    for cmd in dirname mktemp rm; do
        ln -s "$(command -v "$cmd")" "$isolated/$cmd"
    done
    cat > "$isolated/curl" <<'STUB'
#!/bin/sh
while [ "$1" != -o ]; do shift; done
printf 'echo incomplete > "$HOME/ran"\n' > "$2"
exit 18
STUB
    chmod +x "$isolated/curl"
    run env PATH="$isolated" /bin/bash "$root/setup"
    [ "$status" -eq 18 ]
    [ ! -e "$HOME/ran" ]
}
