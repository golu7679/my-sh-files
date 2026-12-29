#!/bin/bash
# Checks the "Configure Domain" editor of nginx-proxy-manager.sh with a real nginx:
#   docker run --rm -v "$PWD":/w:ro nginx:stable bash /w/test-nginx-config.sh
set -e
[[ -f /.dockerenv ]] || { echo "Run me inside the nginx container (see above)."; exit 1; }
source "$(dirname "$0")/nginx-proxy-manager.sh"

systemctl() { :; }
fail() { echo "FAIL: $1"; cat "$F"; exit 1; }
get() { directive_edit get "$F" "$1" "$2"; }
quiet() { "$@" >/tmp/out 2>&1; }

mkdir -p "$NGINX_AVAILABLE" "$NGINX_ENABLED" "$BACKUP_DIR"
echo 'events {} http { include /etc/nginx/sites-enabled/*; }' > /etc/nginx/nginx.conf
D=a.test
F="$NGINX_AVAILABLE/$D"

# What certbot leaves behind: the site, plus a block that only redirects
reset() {
    cat > "$F" <<'CONF'
server {

    server_name a.test;

    location / {

        proxy_pass http://127.0.0.1:3000;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
    }

    listen 81; # managed by Certbot
    include /etc/nginx/mime.types; # managed by Certbot
}
server {
    if ($host = a.test) {
        return 301 https://$host$request_uri;
    } # managed by Certbot

    listen 80;
    server_name a.test;
    return 404; # managed by Certbot
}
CONF
}
reset
ln -sf "$F" "$NGINX_ENABLED/$D"
cp "$F" /tmp/original

# Every catalog example is accepted, readable again and removable. Settings that
# need each other stay set until the end, so they are applied in catalog order.
COUNT=0
while IFS='|' read -r _ KEY SCOPE _ EXAMPLE _; do
    EXAMPLE="${EXAMPLE//@/a_test}"
    if [[ "$KEY" == http2 ]] && [[ "$(nginx -v 2>&1)" == *1.24* ]]; then continue; fi
    quiet apply_setting "$D" "$KEY" "$SCOPE" "$EXAMPLE" || { cat /tmp/out; fail "$KEY $EXAMPLE"; }
    [[ "$KEY" == allow || "$(get "$SCOPE" "$KEY")" == "$EXAMPLE" ]] || fail "read back $KEY: $(get "$SCOPE" "$KEY")"
    COUNT=$((COUNT + 1))
done < <(nginx_catalog)
[[ $(grep -c 'client_max_body_size' "$F") == 1 ]] || fail "redirect block was touched"
[[ $(grep -c 'proxy_set_header Host' "$F") == 1 ]] || fail "duplicate header"

# Changing a value replaces it
reset
quiet apply_setting $D client_max_body_size S 10m
quiet apply_setting $D client_max_body_size S 20m
[[ "$(get S client_max_body_size)" == 20m && $(grep -c client_max_body_size "$F") == 1 ]] || fail "replace"

# A bad value is refused by nginx and rolled back
cp "$F" /tmp/before
quiet apply_setting $D client_max_body_size S banana && fail "bad value accepted"
cmp -s "$F" /tmp/before || fail "no rollback"

# Removing gives the original file back
quiet apply_setting $D client_max_body_size S ""
cmp -s "$F" /tmp/original || fail "remove"

# Allow list ends in "deny all"; a deny list replaces it
quiet apply_setting $D allow S "1.2.3.4 10.0.0.0/8"
[[ "$(grep -E '^ *(allow|deny)' "$F" | tr -s ' \n' ' ')" == " allow 1.2.3.4; allow 10.0.0.0/8; deny all; " ]] || fail "allow list"
quiet apply_setting $D deny S "5.6.7.8"
[[ "$(get S allow)" == "" && "$(get S deny)" == 5.6.7.8 ]] || fail "deny list"

# Adding an include keeps the one certbot added
reset
quiet set_directive $D S "include /etc/nginx/fastcgi_params" "include /etc/nginx/fastcgi_params;"
[[ $(grep -c '^ *include' "$F") == 2 ]] || fail "include"
quiet set_directive $D S "include /etc/nginx/fastcgi_params" ""
cmp -s "$F" /tmp/original || fail "include remove"

# A value cannot break out of its directive
valid_value '"a; b" always' || fail "quoted value refused"
for BAD in '1m; return 200' '1m }' 'a"b' '1m # x' ''; do
    ! valid_value "$BAD" || fail "accepted: $BAD"
done

# The menus themselves: domain 1 > category 1 > setting 1 = 64m, back out
clear() { :; }
quiet configure_domain <<< $'1\n1\n1\n64m\n\n\n\n' || true
[[ "$(get S client_max_body_size)" == 64m ]] || { cat /tmp/out; fail "menu"; }
quiet configure_domain "$D" <<< $'t\n2\n10.0.0.0/8 192.168.1.1\n\ny\n\n\n' || true
[[ "$(get S set_real_ip_from)" == "10.0.0.0/8 192.168.1.1" && "$(get S real_ip_header)" == X-Forwarded-For ]] || { cat /tmp/out; fail "trust proxy"; }
[[ "$(get L 'proxy_set_header X-Forwarded-Proto')" == '$http_x_forwarded_proto' ]] || fail "trust proxy proto"
quiet configure_domain "$D" <<< $'t\n2\n0.0.0.0/0\n\n\n\n' || true
[[ "$(get S set_real_ip_from)" == "10.0.0.0/8 192.168.1.1" ]] || fail "trusted everyone"

echo "OK: $COUNT settings and all checks passed on $(nginx -v 2>&1)"
