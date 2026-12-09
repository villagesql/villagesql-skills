#!/usr/bin/env bash
# Moves every pin in the skills to the newest published version:
#   - the VillageSQL server release that the install skill installs, with the
#     installer copy, its checksum file, and the Docker image digests
#   - the cargo-vsql version that the extension builder installs
#   - the C++ and Rust template commits that the extension builder copies
# Run it from the repository root. It prints one line for each pin it moved,
# and nothing when every pin is current. A person reviews the result before
# it merges; the plugin directory reviews it again after that.
# Needs: gh (signed in), curl, jq, perl, and docker with buildx.
set -euo pipefail

INSTALL=skills/vsql-install-server
BUILDER=skills/vsql-extension-builder
CODEBASES="mysql-8.4 percona-8.4 mysql-9.7"
ARCHES="arm64 amd64"

digest_of() {
    docker buildx imagetools inspect "$1" --format '{{json .Manifest}}' | jq -r .digest
}

# Replaces one exact string with another in the given files.
swap() {
    OLD="$1" NEW="$2" perl -pi -e 's/\Q$ENV{OLD}\E/$ENV{NEW}/g' "${@:3}"
}

# ─── Server release ───
new=$(gh api repos/villagesql/villagesql-server/releases/latest -q .tag_name)
new=${new#release/}
old=$(sed -n 's/.*VSQL_VERSION=\([0-9][0-9.]*\).*/\1/p' "$INSTALL/SKILL.md" | head -1)
[ -n "$old" ] || { echo "No VSQL_VERSION pin in $INSTALL/SKILL.md" >&2; exit 1; }

if [ "$new" != "$old" ]; then
    curl -fsSL "${INSTALLER_URL:-https://install.villagesql.com}" -o "$INSTALL/scripts/install.sh.new"
    if ! grep -q 'install.sha256' "$INSTALL/scripts/install.sh.new"; then
        rm -f "$INSTALL/scripts/install.sh.new"
        echo "The published installer does not read install.sha256." >&2
        exit 1
    fi
    mv "$INSTALL/scripts/install.sh.new" "$INSTALL/scripts/install.sh"
    chmod 755 "$INSTALL/scripts/install.sh"

    {
        gh api "repos/villagesql/villagesql-server/releases/tags/release/$new" \
            -q '.assets[] | "\(.digest // "" | ltrimstr("sha256:"))  \(.name)"'
        for c in $CODEBASES; do
            for a in $ARCHES; do
                d=$(digest_of "villagesql/server:${c}_${new}-${a}")
                echo "${d#sha256:}  villagesql/server:${c}_${new}-${a}"
            done
        done
    } > "$INSTALL/scripts/install.sha256"
    if grep -Evq '^[0-9a-f]{64}  ' "$INSTALL/scripts/install.sha256"; then
        echo "A file or image in release $new has no checksum." >&2
        exit 1
    fi

    for c in $CODEBASES; do
        old_ref=$(grep -o -m1 "villagesql/server:${c}_${old}@sha256:[0-9a-f]\{64\}" "$INSTALL/SKILL.md")
        swap "$old_ref" "villagesql/server:${c}_${new}@$(digest_of "villagesql/server:${c}_${new}")" "$INSTALL/SKILL.md"
    done
    OLD="$old" NEW="$new" perl -pi -e 's/(?<![0-9.])\Q$ENV{OLD}\E(?![0-9])/$ENV{NEW}/g' \
        "$INSTALL/SKILL.md" "$INSTALL/README.md"
    echo "- VillageSQL server: $old to $new, with the installer copy, its checksums, and the image digests"
fi

# ─── cargo-vsql ───
new_cv=$(curl -fsSL -A villagesql-skills-update-pins https://crates.io/api/v1/crates/cargo-vsql | jq -r .crate.max_stable_version)
old_cv=$(sed -n 's/.*cargo install cargo-vsql --version =\([0-9.]*\).*/\1/p' "$BUILDER/SKILL.md")
[ -n "$old_cv" ] || { echo "No cargo-vsql pin in $BUILDER/SKILL.md" >&2; exit 1; }
if [ "$new_cv" != "$old_cv" ]; then
    swap "--version =$old_cv" "--version =$new_cv" "$BUILDER/SKILL.md"
    swap "\`cargo-vsql\` $old_cv:" "\`cargo-vsql\` $new_cv:" "$BUILDER/SKILL.md"
    echo "- cargo-vsql: $old_cv to $new_cv"
fi

# ─── C++ template ───
read -r new_sha new_tree < <(gh api repos/villagesql/vsql-extension-template/commits/main -q '"\(.sha) \(.commit.tree.sha)"')
old_sha=$(grep -o -m1 'checkout --detach [0-9a-f]\{40\}' "$BUILDER/SKILL.md" | awk '{ print $3 }')
old_tree=$(grep -o -m1 'must print `[0-9a-f]\{40\}' "$BUILDER/SKILL.md" | tr -d '`' | awk '{ print $3 }')
[ -n "$old_sha" ] && [ -n "$old_tree" ] || { echo "No C++ template pin in $BUILDER/SKILL.md" >&2; exit 1; }
if [ "$new_sha" != "$old_sha" ]; then
    swap "$old_sha" "$new_sha" "$BUILDER/SKILL.md"
    swap "$old_tree" "$new_tree" "$BUILDER/SKILL.md"
    echo "- vsql-extension-template: ${old_sha:0:12} to ${new_sha:0:12}"
fi

# ─── Rust template ───
new_rs=$(gh api repos/villagesql/vsql-extension-template-rust/commits/main -q .sha)
old_rs=$(grep -o -m1 -- '--revision [0-9a-f]\{40\}' "$BUILDER/references/rust-workflow.md" | awk '{ print $2 }')
[ -n "$old_rs" ] || { echo "No Rust template pin in rust-workflow.md" >&2; exit 1; }
if [ "$new_rs" != "$old_rs" ]; then
    swap "$old_rs" "$new_rs" "$BUILDER/references/rust-workflow.md"
    echo "- vsql-extension-template-rust: ${old_rs:0:12} to ${new_rs:0:12}"
fi
