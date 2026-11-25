#!/usr/bin/env bash
# Finds CrownOS packages that no longer link on an installed system. A package
# declares plain dependencies (depend = ffmpeg), so pacman does not see that a
# new ffmpeg dropped the soname that crownbar needs. This script reads the
# NEEDED entries of every ELF file in the CrownOS packages of one release and
# looks for each soname in the packages that pacman resolves for that release
# against the current Arch and CachyOS databases.
#
#   link-check.sh chain MICROARCH            stable and each release in its manifest
#   link-check.sh channel CHANNEL MICROARCH  one published channel: testing, stable or vX.Y.Z
#   link-check.sh repo DIR MICROARCH         an unsigned resolved repository (manifest.sh resolve)
#
# MICROARCH is generic, v3 or znver4, as in crownos-installer. The reports go
# to CROWNOS_LINK_CHECK_OUTPUT (default target/link-check) as report.md and
# report.json. CROWNOS_REPOSITORY_URL replaces https://repo.crownos.org.
#
# Exit status: 0 no breakage, 1 breakage found, 2 a mirror or an HTTP request
# failed, 3 any other error: a missing tool, a bad argument, an unexpected
# failure.
#
# A soname counts as provided when a file of that name is in usr/lib or in a
# RUNPATH directory of the file that needs it. The check does not see libraries
# that a program loads with dlopen.

set -Eeuo pipefail
shopt -s nullglob

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=scripts/lib.sh
source "$root/scripts/lib.sh"

readonly repository_url=${CROWNOS_REPOSITORY_URL:-https://repo.crownos.org}
readonly output=${CROWNOS_LINK_CHECK_OUTPUT:-$root/target/link-check}
readonly keyring=$root/packaging/crownos-keyring
readonly chain_blocking_packages='^(crownos-update|crownos-settings|crownpositor|crownos-base)$'
readonly max_attempts=4

infrastructure_error() {
    printf 'error: %s\n' "$*" >&2
    exit 2
}
die() {
    printf 'error: %s\n' "$*" >&2
    exit 3
}
trap 'exit 3' ERR

require_tools bsdtar curl gpg gpgv jq pacman python3 readelf
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
readonly work
readonly snapshot_database=$work/snapshot cache=$work/cache gpg_directory=$work/gpg
readonly findings=$work/findings.tsv notices=$work/notices.txt
: >"$findings"
: >"$notices"

retry() {
    local attempt=1
    until "$@"; do
        ((attempt < max_attempts)) || return 1
        sleep $((attempt * 10))
        ((attempt++))
    done
}

fetch() {
    retry curl --fail --silent --show-error --location --output "$2" "$1" || infrastructure_error "cannot download $1"
}

http_status() { curl --silent --location --head --output /dev/null --write-out '%{http_code}' "$1" || true; }

# shellcheck disable=SC2329
pacman_as_root() {
    if ((EUID == 0)); then pacman "$@"; else fakeroot -- pacman "$@"; fi
}

record_finding() { printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$@" >>"$findings"; }

note() { printf '%s\n' "$*" | tee -a "$notices"; }

# The repositories, their order, the architectures and the mirrors follow
# crownos-installer src/engine/repos.rs (pacman_conf and rebuilds). Change both
# together. Arch and CachyOS carry SigLevel Never here: the check reads their
# databases and never installs from them. The mirrorlists list only the first
# mirror, with the architecture of the repository written out because Arch's
# pacman does not know $arch_v3.
# shellcheck disable=SC2016
installed_pacman_conf() {
    local microarch=$1 crownos_server=${2:-} crownos_signature_level=${3:-} architectures rebuilt_directory='' repository
    local rebuilt=()
    case $microarch in
        generic) architectures=x86_64 ;;
        v3)
            architectures='x86_64 x86_64_v3' rebuilt_directory=x86_64_v3
            rebuilt=(cachyos-v3 cachyos-core-v3 cachyos-extra-v3)
            ;;
        znver4)
            architectures='x86_64 x86_64_v3 x86_64_v4' rebuilt_directory=x86_64_v4
            rebuilt=(cachyos-znver4 cachyos-core-znver4 cachyos-extra-znver4)
            ;;
        *) die "the microarchitecture is generic, v3 or znver4, not $microarch" ;;
    esac
    printf '[options]\nArchitecture = %s\nSigLevel = Required DatabaseOptional\n' "$architectures"
    for repository in "${rebuilt[@]}"; do
        printf '\n[%s]\nSigLevel = Never\nServer = https://mirror.cachyos.org/repo/%s/$repo\n' "$repository" "$rebuilt_directory"
    done
    printf '\n[cachyos]\nSigLevel = Never\nServer = https://mirror.cachyos.org/repo/$arch/$repo\n'
    for repository in core extra multilib; do
        printf '\n[%s]\nSigLevel = Never\nServer = https://geo.mirror.pkgbuild.com/$repo/os/$arch\n' "$repository"
    done
    [[ -z $crownos_server ]] || printf '\n[crownos]\nSigLevel = %s\nServer = %s\n' "$crownos_signature_level" "$crownos_server"
}

trust_crownos_key() {
    local fingerprint
    mkdir -m 700 "$gpg_directory"
    gpg --homedir "$gpg_directory" --batch --quiet --import "$keyring/crownos.gpg"
    IFS=: read -r fingerprint _ <"$keyring/crownos-trusted"
    printf '%s:6:\n' "$fingerprint" | gpg --homedir "$gpg_directory" --batch --quiet --import-ownertrust 2>/dev/null
}

verify_signature() {
    gpgv --quiet --keyring "$keyring/crownos.gpg" -- "$1.sig" "$1" 2>/dev/null ||
        infrastructure_error "the signature of $1 does not verify"
}

snapshot_third_party_databases() {
    local microarch=$1 conf=$work/snapshot.conf
    mkdir -p "$snapshot_database/sync" "$cache"
    installed_pacman_conf "$microarch" >"$conf"
    retry pacman_as_root --config "$conf" --dbpath "$snapshot_database" -Sy || infrastructure_error "cannot download the Arch and CachyOS databases"
    retry pacman_as_root --config "$conf" --dbpath "$snapshot_database" -Fy || infrastructure_error "cannot download the Arch and CachyOS file lists"
}

# Hard links share the snapshot. crownos.files is a copy of crownos.db: it
# holds no file lists, and pacman -F needs a file for each repository.
prepare_release_database() {
    local database=$1 crownos_database=$2
    mkdir -p "$database/sync"
    cp --link -- "$snapshot_database"/sync/* "$database/sync/"
    cp -- "$crownos_database" "$database/sync/crownos.db"
    cp -- "$crownos_database" "$database/sync/crownos.files"
}

# Prints "package elf soname runpath" for each NEEDED entry of each ELF file.
needed_libraries() {
    local package_directory package file
    for package_directory in "$1"/*/; do
        package=${package_directory%/}
        package=${package##*/}
        while IFS= read -r -d '' file; do
            readelf -dW -- "$file" 2>/dev/null |
                awk -v package="$package" -v elf="/${file#"$package_directory"}" '
                    function bracketed() { match($0, /\[[^]]*\]/); return substr($0, RSTART + 1, RLENGTH - 2) }
                    /\(NEEDED\)/ { needed[++count] = bracketed() }
                    /\((RUNPATH|RPATH)\)/ { runpath = bracketed() }
                    END { for (i = 1; i <= count; i++) printf "%s\t%s\t%s\t%s\n", package, elf, needed[i], runpath }' || true
        done < <(find "$package_directory" -type f \( -perm /111 -o -name '*.so' -o -name '*.so.*' \) -print0)
    done
}

# Reads the paths that the packages provide, then the rows of needed_libraries,
# and prints the rows whose soname is in no directory that the loader searches.
# That is usr/lib and the RUNPATH of the file, with $ORIGIN written out.
unresolved_libraries() {
    awk -F'\t' '
        function normalize(path,   count, parts, i, kept, result) {
            count = split(path, parts, "/")
            for (i = 1; i <= count; i++) {
                if (parts[i] == "" || parts[i] == ".") continue
                if (parts[i] == "..") { if (kept > 0) kept--; continue }
                stack[++kept] = parts[i]
            }
            for (i = 1; i <= kept; i++) result = result (i > 1 ? "/" : "") stack[i]
            if (result ~ /^(lib|lib64|usr\/lib64)(\/|$)/) sub(/^(lib|lib64|usr\/lib64)/, "usr/lib", result)
            return result
        }
        NR == FNR { have[$1] = 1; next }
        {
            origin = $2
            sub(/\/[^\/]*$/, "", origin)
            directories = split("usr/lib:" $4, runpath, ":")
            found = 0
            for (i = 1; i <= directories && !found; i++) {
                directory = runpath[i]
                gsub(/\$ORIGIN|\$\{ORIGIN\}/, origin, directory)
                if (have[normalize(directory) "/" $3]) found = 1
            }
            if (!found) print
        }' "$1" "$2"
}

# $@ is the pacman command line of the release.
now_provided_by() {
    local library=${1%%.so*} pattern
    pattern=${library//./\\.}
    pattern=${pattern//+/\\+}
    "${@:2}" -Fx --machinereadable "(^|/)$pattern\\.so[.0-9]*\$" 2>/dev/null |
        tr '\0' ' ' | awk '{ n = split($4, parts, "/"); print $2 ":" parts[n] }' | sort -u | paste -sd, || true
}

check_release() {
    local release=$1 microarch=$2 seeds=$3 server=$4 signature_level=$5 crownos_database=$6
    local database=$work/database-$release extract=$work/extract-$release resolved=$work/resolved-$release.txt
    local repository name version architecture file targets third_party package elf soname package_directory
    prepare_release_database "$database" "$crownos_database"
    installed_pacman_conf "$microarch" "$server" "$signature_level" >"$work/$release.conf"
    local pacman_command=(pacman --config "$work/$release.conf" --dbpath "$database" --cachedir "$cache" --gpgdir "$gpg_directory" --noconfirm)

    mapfile -t seed_names <"$seeds"
    if ! "${pacman_command[@]}" -Sp --print-format '%r %n %v %a %f' "${seed_names[@]}" >"$resolved" 2>"$work/pacman.err"; then
        record_finding "$release" "$microarch" - - "pacman cannot resolve the packages: $(tr '\n' ' ' <"$work/pacman.err")" -
        return
    fi

    while read -r name repository; do
        record_finding "$release" "$microarch" "$name" - "shadowed by the $repository repository" -
    done < <("${pacman_command[@]}" -Sl | awk '$1 == "crownos" { ours[$2] = 1; next } { others[$2] = $1 } END { for (name in ours) if (name in others) print name, others[name] }')
    mapfile -t targets < <(awk '$1 == "crownos" && $4 != "any" { print $1 "/" $2 }' "$resolved")
    ((${#targets[@]} == 0)) || retry pacman_as_root "${pacman_command[@]:1}" -Sw -dd "${targets[@]}" >/dev/null ||
        infrastructure_error "cannot download the CrownOS packages of $release"
    rm -rf -- "$extract"
    mkdir -p -- "$extract"
    while read -r repository name version architecture file; do
        [[ $repository == crownos && $architecture != any ]] || continue
        mkdir -- "$extract/$name"
        bsdtar -xf "$cache/$file" -C "$extract/$name" || die "cannot unpack $file"
    done <"$resolved"
    chmod -R u+rwX -- "$extract"

    mapfile -t third_party < <(awk '$1 != "crownos" { print $1 "/" $2 }' "$resolved")
    {
        "${pacman_command[@]}" -Fl "${third_party[@]}" | awk '$2 ~ /\.so(\.|$)/ { print $2 }'
        for package_directory in "$extract"/*/; do
            (cd -- "$package_directory" && find . \( -type f -o -type l \) -printf '%P\n')
        done
    } | sort -u >"$work/provided.txt"
    needed_libraries "$extract" >"$work/needed.tsv"

    while IFS=$'\t' read -r package elf soname _; do
        record_finding "$release" "$microarch" "$package" "$elf" "$soname" "$(now_provided_by "$soname" "${pacman_command[@]}")"
    done < <(unresolved_libraries "$work/provided.txt" "$work/needed.tsv")
    rm -rf -- "$extract"
}

install_base_names() { "$root/scripts/packages.sh" names install-base; }

check_published() {
    local reference=$1 microarch=$2 directory=$work/published-$1
    mkdir -p "$directory"
    fetch "$repository_url/$reference/manifest.toml" "$directory/manifest.toml"
    fetch "$repository_url/$reference/manifest.toml.sig" "$directory/manifest.toml.sig"
    verify_signature "$directory/manifest.toml"
    fetch "$repository_url/$reference/x86_64/crownos.db" "$directory/crownos.db"
    fetch "$repository_url/$reference/x86_64/crownos.db.sig" "$directory/crownos.db.sig"
    verify_signature "$directory/crownos.db"
    {
        toml json "$directory/manifest.toml" | jq -r '.packages[]'
        install_base_names
    } >"$directory/seeds.txt"
    check_release "$reference" "$microarch" "$directory/seeds.txt" "$repository_url/$reference/\$arch" 'Required DatabaseOptional' "$directory/crownos.db"
}

check_chain() {
    local microarch=$1 directory=$work/published-stable release oldest_published=false
    mkdir -p "$directory"
    fetch "$repository_url/stable/manifest.toml" "$directory/manifest.toml"
    fetch "$repository_url/stable/manifest.toml.sig" "$directory/manifest.toml.sig"
    verify_signature "$directory/manifest.toml"
    check_published stable "$microarch"
    while read -r release; do
        case $(http_status "$repository_url/v$release/manifest.toml") in
            200)
                oldest_published=true
                check_published "v$release" "$microarch"
                ;;
            404)
                if $oldest_published; then
                    record_finding "v$release" "$microarch" - - "the repository repo-v$release is not published" -
                else
                    note "v$release has no published repository and is older than the oldest one that has: skipped"
                fi
                ;;
            *) infrastructure_error "cannot read $repository_url/v$release/manifest.toml" ;;
        esac
    done < <(toml json "$directory/manifest.toml" | jq -r '.releases[]')
}

check_repository_directory() {
    local directory microarch=$2
    directory=$(realpath -- "$1")
    [[ -f $directory/crownos.db ]] || die "$directory holds no crownos.db"
    {
        "$root/scripts/manifest.sh" names installed
        install_base_names
    } >"$work/candidate-seeds.txt"
    check_release candidate "$microarch" "$work/candidate-seeds.txt" "file://$directory" Never "$directory/crownos.db"
}

write_reports() {
    mkdir -p -- "$output"
    jq -R -s --arg chain_blocking "$chain_blocking_packages" '
        [split("\n")[] | select(length > 0) | split("\t")
         | {release: .[0], microarch: .[1], package: .[2], elf: .[3], missing: .[4], now_provided_by: .[5]}
         | .severity = (if (.package | test($chain_blocking)) or .package == "-" then "chain-blocking" else "degraded" end)]
        | unique' "$findings" >"$output/report.json"
    {
        printf '# CrownOS link check\n\n'
        if [[ -s $notices ]]; then sed 's/^/- /' "$notices"; printf '\n'; fi
        if [[ $(jq length "$output/report.json") == 0 ]]; then
            printf 'Every shared library of the checked releases is provided.\n'
        else
            printf '| Severity | Release | Arch | Package | File | Missing | Now provided by |\n|---|---|---|---|---|---|---|\n'
            jq -r '.[] | "| \(.severity) | \(.release) | \(.microarch) | \(.package) | \(.elf) | \(.missing) | \(.now_provided_by) |"' \
                "$output/report.json"
        fi
    } >"$output/report.md"
    cat "$output/report.md"
}

usage='usage: link-check.sh chain MICROARCH | channel CHANNEL MICROARCH | repo DIR MICROARCH'
command=${1:-}
shift || die "$usage"
trust_crownos_key
case $command in
    chain)
        (($# == 1)) || die "$usage"
        snapshot_third_party_databases "$1"
        check_chain "$1"
        ;;
    channel)
        (($# == 2)) || die "$usage"
        snapshot_third_party_databases "$2"
        check_published "$1" "$2"
        ;;
    repo)
        (($# == 2)) || die "$usage"
        snapshot_third_party_databases "$2"
        check_repository_directory "$1" "$2"
        ;;
    *) die "$usage" ;;
esac
write_reports
status=0
[[ $(jq length "$output/report.json") == 0 ]] || status=1
exit "$status"
