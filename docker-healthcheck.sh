#!/bin/bash
set -e

# Parse legacy KEY=value settings without executing the mounted file.
config="$VOLUME/etc/docker-healthcheck.conf"
HC_IP=127.0.0.1 HC_PORT=3050 HC_USER= HC_PASS= HC_DB=
if [[ -f $config ]]; then
    while IFS= read -r line || [[ -n $line ]]; do
        if [[ $line =~ ^[[:blank:]]*(HC_IP|HC_PORT|HC_USER|HC_PASS|HC_DB)=(.*)$ ]]; then
            key=${BASH_REMATCH[1]} value=${BASH_REMATCH[2]}
            value=${value%$'\r'}
            case $value in
                \"*\") value=${value:1:-1} ;;
                \'*\') value=${value:1:-1} ;;
            esac
            printf -v "$key" '%s' "$value"
        fi
    done < "$config"
fi

if [[ -z $HC_USER || -z $HC_PASS || -z $HC_DB ]]; then
    exec nc -z -w 2 -- "$HC_IP" "$HC_PORT"
fi
exec isql -bail -user "$HC_USER" -password "$HC_PASS" "$HC_IP/$HC_PORT:$HC_DB" <<'SQL'
SHOW DATABASE;
QUIT;
SQL
