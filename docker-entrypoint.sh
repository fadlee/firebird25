#!/bin/bash
set -euo pipefail
export LC_ALL=C

command=${1:-}
if [[ ${command##*/} != fbguard ]]; then
    exec "$@"
fi

fail() { printf '%s\n' "$*" >&2; exit 1; }

bootstrap() {
    local tool=$1
    shift
    if [[ -x $PREFIX/bin/fbserver ]]; then
        # SS has no local engine in its client library.
        LD_LIBRARY_PATH="$PREFIX/bootstrap" "$PREFIX/bootstrap/$tool" "$@"
    else
        "$PREFIX/bin/$tool" "$@"
    fi
}

file_env() {
    local var=$1 file=${1}_FILE value=${!1:-}
    if [[ -n ${!file:-} ]]; then
        [[ -z $value ]] || fail "$var and $file are mutually exclusive"
        value=$(< "${!file}")
    fi
    printf -v "$var" '%s' "$value"
}

new_password() { openssl rand -base64 6; }

# Firebird 2.5 uses only the first eight bytes. gsec also treats spaces and
# a leading hyphen as argument delimiters.
check_password() {
    [[ $2 != -* && $2 != *[[:space:][:cntrl:]]* ]] || fail "Invalid $1 for Firebird 2.5"
    if (( ${#2} > 8 )); then printf '%s: only the first eight bytes are used\n' "$1" >&2; fi
}

file_env FIREBIRD_DATABASE
file_env FIREBIRD_USER
file_env FIREBIRD_PASSWORD

case $FIREBIRD_DATABASE in
    .|..|*/*|*[[:cntrl:]]*) fail 'FIREBIRD_DATABASE must be a filename, not a path' ;;
esac
[[ -z $FIREBIRD_USER || $FIREBIRD_USER =~ ^[a-zA-Z][a-zA-Z0-9_$]{0,30}$ ]] \
    || fail 'FIREBIRD_USER must be an unquoted Firebird identifier'

umask 077
mkdir -p "$VOLUME/system" "$VOLUME/log" "$DBPATH" /var/firebird/run
chown firebird:firebird "$VOLUME/system" "$VOLUME/log" "$DBPATH" /var/firebird/run
if [[ ! -d $VOLUME/etc ]]; then
    cp -a "$PREFIX/skel/etc" "$VOLUME/etc"
fi

if [[ ! -e $VOLUME/system/security2.fdb ]]; then (
    file_env ISC_PASSWORD
    sysdba_password=${ISC_PASSWORD:-$(new_password)}
    unset ISC_USER ISC_PASSWORD
    check_password ISC_PASSWORD "$sysdba_password"
    work=$(mktemp -d "$VOLUME/system/.init.XXXXXX")
    trap 'rm -rf -- "$work"; if [[ -n ${credentials:-} ]]; then rm -f -- "$credentials"; fi' EXIT
    cp "$PREFIX/skel/system/security2.fdb" "$work/security2.fdb"
    bootstrap gsec -database "$work/security2.fdb" -modify SYSDBA -pw "$sysdba_password"
    chown firebird:firebird "$work/security2.fdb"
    credentials=$(mktemp "$VOLUME/etc/.SYSDBA.password.XXXXXX")
    printf 'ISC_USER=SYSDBA\nISC_PASSWD=%q\nISC_PASSWORD=%q\n' "$sysdba_password" "$sysdba_password" > "$credentials"
    mv -T "$credentials" "$VOLUME/etc/SYSDBA.password"
    mv -T "$work/security2.fdb" "$VOLUME/system/security2.fdb"
); fi
unset ISC_USER ISC_PASSWORD

# The old image ran initialization as root. Transfer root-owned data to the
# firebird account, without following symlinks or touching other mounted trees.
find "$DBPATH" -xdev -uid 0 \( -type d -o -type f \) -execdir chown --from=0 -h firebird:firebird -- {} +
for file in "$VOLUME/system/security2.fdb" "$VOLUME/log/firebird.log" /var/firebird/run/fb_guard; do
    if [[ -f $file && ! -L $file ]]; then chown --from=0 -h firebird:firebird -- "$file"; fi
done

if [[ -n $FIREBIRD_DATABASE && ! -e $DBPATH/$FIREBIRD_DATABASE ]]; then (
    owner=${FIREBIRD_USER^^}
    if [[ -n $owner && $owner != SYSDBA ]]; then
        password=$FIREBIRD_PASSWORD
        secret="$VOLUME/etc/$owner.password"
        users=$(bootstrap gsec -display "$owner")
        if ! awk -v user="$owner" '$1 == user && NF >= 3 {found=1} END {exit !found}' <<< "$users"; then
            if [[ -z $password ]]; then
                password=$(new_password)
                printf '%s\n' "$password" > "$secret"
            fi
            check_password FIREBIRD_PASSWORD "$password"
            bootstrap gsec -add "$owner" -pw "$password"
        elif [[ -z $password ]]; then
            [[ -f $secret ]] || fail "Set FIREBIRD_PASSWORD for existing user $owner"
            password=$(< "$secret")
        fi
    fi
    work=$(mktemp -d "$DBPATH/.init.XXXXXX")
    trap 'rm -rf -- "$work"' EXIT
    if [[ -n ${password:-} ]]; then
        export ISC_USER="$owner" ISC_PASSWORD="$password"
    fi
    printf "CREATE DATABASE '%s/database.fdb' DEFAULT CHARACTER SET UTF8;\nQUIT;\n" \
        "$work" | bootstrap isql -bail
    chown firebird:firebird "$work/database.fdb"
    mv -T "$work/database.fdb" "$DBPATH/$FIREBIRD_DATABASE"
); fi

exec gosu firebird "$@"
