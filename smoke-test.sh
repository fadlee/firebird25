#!/bin/bash
set -euo pipefail

image=${1:-firebird:2.5.9-arm64}
platform=${2:-linux/arm64}
fixture=${3:-}
variant=${4:-sc}
if [[ $image == --seed ]]; then variant=${3:-sc}; fi
case $variant in
    sc) server=fb_smp_server; digest=00b80810d5fc005e296f17967691a7270888655816f116da76de024d17288429 ;;
    ss) server=fbserver; digest=b363e72627bd74ab5e2d77b9de621d3d5942eb803147d819b62e6e5782f78d01 ;;
    *) echo 'Expected variant sc or ss' >&2; exit 1 ;;
esac
prefix=/usr/local/firebird

if [[ $image != --seed ]]; then
    [[ $(docker image inspect --format '{{.Os}}/{{.Architecture}}' "$image") == "$platform" ]]
fi

volume=$(docker volume create)
mount="type=volume,src=$volume,dst=/firebird"
container=
cleanup() {
    if [[ -n $container ]]; then docker rm -f "$container" >/dev/null; fi
    docker volume rm "$volume" >/dev/null
}
trap cleanup EXIT

wait_healthy() {
    local state
    for ((i=0; i<30; i++)); do
        state=$(docker inspect --format '{{.State.Status}}/{{.State.Health.Status}}' "$container")
        case $state in
            running/healthy) return ;;
            running/*) sleep 1 ;;
            *) break ;;
        esac
    done
    docker logs "$container" >&2
    printf 'Firebird not healthy: %s\n' "$state" >&2
    return 1
}

sql() {
    docker exec -i "$container" "$prefix/bin/isql" -bail -user "$1" -password "$2" "127.0.0.1:$3"
}

seed_database() {
    wait_healthy
    sql app "$1" /firebird/data/smoke.fdb <<'SQL'
CREATE TABLE smoke (label VARCHAR(20) CHARACTER SET UTF8 COLLATE UNICODE_CI);
INSERT INTO smoke VALUES ('Persisted');
COMMIT;
SQL
}

if [[ $image == --seed ]]; then
    seed=${2:?usage: smoke-test.sh --seed OUTPUT.tar [sc|ss]}
    container=$(docker run -d --platform linux/amd64 --health-interval 2s --mount "$mount" \
        -e ISC_PASSWORD=SmokeDBA -e FIREBIRD_DATABASE=smoke.fdb \
        -e FIREBIRD_USER=app -e FIREBIRD_PASSWORD=SmokeApp "jacobalberty/firebird@sha256:$digest")
    seed_database SmokeApp
    docker exec -i "$container" sh -c 'cat >> /firebird/etc/aliases.conf' <<'EOF'

smoke = /firebird/data/smoke.fdb
EOF
    docker exec -i "$container" sh -c 'cat > /firebird/etc/docker-healthcheck.conf' <<'EOF'
HC_USER=app
HC_PASS="SmokeApp"
HC_DB=smoke
EOF
    docker exec "$container" pkill -TERM -x fbguard
    [[ $(timeout 20 docker wait "$container") == 0 ]]
    docker cp -a "$container:/firebird/." - > "$seed"
    exit
fi

tmp=$(mktemp)
trap 'rm -f -- "$tmp"; cleanup' EXIT
printf 'SmokeDBA\n' > "$tmp"
app_password="O'Brien!"
container=$(docker run -d --mount "$mount" \
    --mount "type=bind,src=$tmp,dst=/run/secrets/sysdba,readonly" \
    -e ISC_PASSWORD_FILE=/run/secrets/sysdba -e FIREBIRD_DATABASE=smoke.fdb \
    -e FIREBIRD_USER=app -e FIREBIRD_PASSWORD="$app_password" "$image")
seed_database "$app_password"
version=$(docker exec "$container" "$prefix/bin/$server" -z)
[[ $version == *2.5.9.27139* ]]
# Reproduce the ownership of a database initialized by the legacy entrypoint.
docker exec "$container" chown 0:0 /firebird/data/smoke.fdb
docker stop -t 10 "$container" >/dev/null
[[ $(docker inspect --format '{{.State.ExitCode}}' "$container") == 0 ]]
docker rm "$container" >/dev/null
container=

restart() {
    container=$(docker run -d --mount "$mount" -e TZ=Asia/Jakarta \
        -e ISC_PASSWORD=Ignored1 -e ISC_PASSWORD_FILE=/not-mounted -e FIREBIRD_DATABASE=smoke.fdb \
        -e FIREBIRD_USER=app -e FIREBIRD_PASSWORD=Ignored2 "$image" fbguard)
    wait_healthy
    [[ $(docker exec "$container" date +%z) == +0700 ]]
}

check_data() {
    local result
    result=$(sql "$1" "$2" "$3" <<'SQL'
SELECT 'SMOKE_OK' FROM smoke WHERE label = 'persisted';
SQL
    )
    [[ $result == *SMOKE_OK* ]]
}

restart
check_data SYSDBA SmokeDBA /firebird/data/smoke.fdb
check_data app "$app_password" /firebird/data/smoke.fdb
printf '%s\n' "PASS: $platform/$variant, $version; TCP login, ICU collation, shutdown, and persistence"

if [[ -n $fixture ]]; then
    docker rm -f "$container" >/dev/null
    container=
    docker volume rm "$volume" >/dev/null
    volume=$(docker volume create)
    mount="type=volume,src=$volume,dst=/firebird"
    docker run --rm -i --mount "$mount" "$image" tar -xpf - --numeric-owner -C /firebird < "$fixture"
    restart
    check_data SYSDBA SmokeDBA smoke
    check_data app SmokeApp smoke
    sql app SmokeApp smoke <<'SQL'
INSERT INTO smoke VALUES ('After cutover');
COMMIT;
SQL
    docker exec "$container" "$prefix/docker-healthcheck.sh" >/dev/null
    docker exec "$container" sed -i 's/^HC_PASS=.*/HC_PASS=Wrong123/' /firebird/etc/docker-healthcheck.conf
    if docker exec "$container" "$prefix/docker-healthcheck.sh" >/dev/null 2>&1; then
        echo 'Healthcheck accepted an incorrect password' >&2
        exit 1
    fi
    printf '%s\n' "PASS: jacobalberty/firebird:v2.5.9-$variant volume on $platform; aliases, credentials, and SQL healthcheck"
fi
