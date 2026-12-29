#!/bin/bash

# Ensure the script is run with bash
if [ -z "$BASH_VERSION" ]; then
    exec bash "$0" "$@"
fi

########################################################
# Proxy Manager V2
# Author: Golu Rajak
# Version: 1.0
########################################################

set -e

NGINX_AVAILABLE="/etc/nginx/sites-available"
NGINX_ENABLED="/etc/nginx/sites-enabled"

BASE_DIR="/opt/proxy-manager"
BACKUP_DIR="$BASE_DIR/backups"


GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

###########################################
# UI
###########################################

success() {
    printf "${GREEN}%s${NC}\n" "$1"
}

error() {
    printf "${RED}%s${NC}\n" "$1"
}

warning() {
    printf "${YELLOW}%s${NC}\n" "$1"
}

info() {
    printf "${BLUE}%s${NC}\n" "$1"
}

pause() {
    read -p "Press Enter to continue..."
}

###########################################
# REQUIREMENTS
###########################################

require_root() {
    if [[ $EUID -ne 0 ]]; then
        error "Please run with sudo."
        exit 1
    fi
}

install_dependencies() {

    if ! command -v nginx >/dev/null; then
        info "Installing nginx..."
        apt update
        apt install -y nginx
    fi

    if ! command -v curl >/dev/null; then
        apt install -y curl
    fi

    if ! command -v dig >/dev/null; then
        apt install -y dnsutils
    fi

    if ! command -v openssl >/dev/null; then
        apt install -y openssl
    fi
}

###########################################
# NGINX
###########################################

reload_nginx() {

    if nginx -t; then
        systemctl reload nginx
        success "Nginx reloaded."
    else
        error "Nginx config validation failed."
    fi
}

nginx_status() {
    systemctl status nginx --no-pager
}

###########################################
# HELPERS
###########################################

proxy_exists() {

    local DOMAIN="$1"

    [[ -f "$NGINX_AVAILABLE/$DOMAIN" ]]
}

get_proxy_port() {

    local DOMAIN="$1"

    grep -E 'proxy_pass[[:space:]]' "$NGINX_AVAILABLE/$DOMAIN" \
        | grep -oE '[0-9]+' \
        | tail -1
}

get_ssl_expiry() {

    local DOMAIN="$1"
    local CERT_FILE="/etc/letsencrypt/live/$DOMAIN/cert.pem"

    if [[ -f "$CERT_FILE" ]] && command -v openssl >/dev/null; then
        local END_DATE
        END_DATE=$(openssl x509 -enddate -noout -in "$CERT_FILE" 2>/dev/null | cut -d= -f2)
        if [[ -n "$END_DATE" ]]; then
            date -d "$END_DATE" "+%Y-%m-%d" 2>/dev/null || date -j -f "%b %d %T %Y %Z" "$END_DATE" "+%Y-%m-%d" 2>/dev/null || echo "$END_DATE"
        else
            echo "N/A"
        fi
    else
        echo "N/A"
    fi
}

clean_domain() {

    local INPUT="$1"

    echo "$INPUT" | sed -e 's|^https*://||' -e 's|/.*||' -e 's|::.*||' | tr '[:upper:]' '[:lower:]'
}

validate_port() {

    [[ "$1" =~ ^[0-9]+$ ]] && [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
}

###########################################
# ADD PROXY
###########################################

add_proxy() {

    clear

    echo "Create Reverse Proxy"
    echo

    read -p "Domain: " DOMAIN
    DOMAIN=$(clean_domain "$DOMAIN")
    read -p "Application Port: " PORT

    if [[ -z "$DOMAIN" || -z "$PORT" ]]; then
        error "Domain and port required."
        return
    fi

    if ! validate_port "$PORT"; then
        error "Invalid port number (must be between 1 and 65535)."
        return
    fi

    if proxy_exists "$DOMAIN"; then
        error "Domain already exists."
        return
    fi

    cat > "$NGINX_AVAILABLE/$DOMAIN" <<EOF
server {

    listen 80;
    server_name $DOMAIN;

    location / {

        proxy_pass http://127.0.0.1:$PORT;

        proxy_http_version 1.1;

        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;

        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
    }
}
EOF

    ln -sf \
        "$NGINX_AVAILABLE/$DOMAIN" \
        "$NGINX_ENABLED/$DOMAIN"

    reload_nginx

    success "Proxy created."
    success "$DOMAIN -> localhost:$PORT"

    echo
    read -p "Configure size limits, timeouts, headers etc. now? (y/n): " CONFIRM
    if [[ "$CONFIRM" == "y" ]]; then
        configure_domain "$DOMAIN"
    fi
}


###########################################
# ADD STATIC WEBSITE
###########################################

add_static_website() {

    clear

    echo "Deploy Static Website"
    echo

    read -p "Domain: " DOMAIN
    DOMAIN=$(clean_domain "$DOMAIN")
    read -p "Website Path: " WEBSITE_PATH

    if [[ -z "$DOMAIN" || -z "$WEBSITE_PATH" ]]; then
        error "Domain and website path are required."
        return
    fi

    if proxy_exists "$DOMAIN"; then
        error "Domain already exists."
        return
    fi

    if [[ ! -d "$WEBSITE_PATH" ]]; then
        error "Directory does not exist."
        return
    fi

    if [[ ! -f "$WEBSITE_PATH/index.html" ]]; then
        warning "index.html not found."
        read -p "Continue anyway? (y/n): " CONFIRM

        [[ "$CONFIRM" != "y" ]] && return
    fi

    cat > "$NGINX_AVAILABLE/$DOMAIN" <<EOF
server {

    listen 80;
    server_name $DOMAIN;

    root $WEBSITE_PATH;
    index index.html;

    location / {
        try_files \$uri \$uri/ /index.html;
    }

    access_log /var/log/nginx/${DOMAIN}.access.log;
    error_log /var/log/nginx/${DOMAIN}.error.log;
}
EOF

    ln -sf \
        "$NGINX_AVAILABLE/$DOMAIN" \
        "$NGINX_ENABLED/$DOMAIN"

    reload_nginx

    success "Static website deployed."
    success "$DOMAIN -> $WEBSITE_PATH"

    echo

    read -p "Enable SSL now? (y/n): " SSL

    if [[ "$SSL" == "y" ]]; then

        if ! command -v certbot >/dev/null; then

            apt update

            apt install -y \
                certbot \
                python3-certbot-nginx
        fi

        certbot \
            --nginx \
            -d "$DOMAIN"
    fi
}

###########################################
# DELETE PROXY
###########################################

delete_proxy() {

    clear

    if ! select_domain_prompt "Domain to delete (number or name): "; then
        return
    fi
    DOMAIN="$SELECTED_DOMAIN"

    if ! proxy_exists "$DOMAIN"; then
        error "Proxy not found."
        return
    fi

    echo
    warning "This will remove proxy:"
    echo "$DOMAIN"
    echo

    read -p "Continue? (y/n): " CONFIRM

    [[ "$CONFIRM" != "y" ]] && return

    rm -f "$NGINX_ENABLED/$DOMAIN"
    rm -f "$NGINX_AVAILABLE/$DOMAIN"

    reload_nginx

    success "Proxy deleted."
}

###########################################
# LIST PROXIES
###########################################

list_proxies() {

    clear

    printf "\n"

    printf "%-4s %-35s %-10s %-10s %-15s\n" \
        "#" \
        "DOMAIN" \
        "STATUS" \
        "PORT" \
        "SSL EXPIRY"

    printf "%-4s %-35s %-10s %-10s %-15s\n" \
        "---" \
        "------" \
        "------" \
        "----" \
        "----------"

    DOMAINS_LIST=()
    local i=1

    for file in "$NGINX_AVAILABLE"/*; do

        [[ -f "$file" ]] || continue

        DOMAIN=$(basename "$file")
        DOMAINS_LIST+=("$DOMAIN")

        PORT=$(get_proxy_port "$DOMAIN")

        if [[ -L "$NGINX_ENABLED/$DOMAIN" ]]; then
            STATUS="ACTIVE"
        else
            STATUS="DISABLED"
        fi

        SSL_EXPIRY=$(get_ssl_expiry "$DOMAIN")

        printf "%-4s %-35s %-10s %-10s %-15s\n" \
            "$i" \
            "$DOMAIN" \
            "$STATUS" \
            "${PORT:-N/A}" \
            "$SSL_EXPIRY"

        ((i++))
    done

    echo
}

select_domain_prompt() {

    local PROMPT_TEXT="${1:-Select Domain (number or name): }"

    list_proxies

    if [[ ${#DOMAINS_LIST[@]} -eq 0 ]]; then
        error "No domain proxies available."
        SELECTED_DOMAIN=""
        return 1
    fi

    read -p "$PROMPT_TEXT" CHOICE
    CHOICE=$(clean_domain "$CHOICE")

    if [[ -z "$CHOICE" ]]; then
        SELECTED_DOMAIN=""
        return 1
    fi

    if [[ "$CHOICE" =~ ^[0-9]+$ ]]; then
        if [[ "$CHOICE" -ge 1 && "$CHOICE" -le "${#DOMAINS_LIST[@]}" ]]; then
            SELECTED_DOMAIN="${DOMAINS_LIST[$((CHOICE - 1))]}"
            return 0
        else
            error "Invalid domain selection number."
            SELECTED_DOMAIN=""
            return 1
        fi
    else
        SELECTED_DOMAIN="$CHOICE"
        return 0
    fi
}

###########################################
# SEARCH PROXY
###########################################

search_proxy() {

    clear

    read -p "Search Domain: " SEARCH
    SEARCH=$(clean_domain "$SEARCH")

    echo

    printf "%-35s %-10s %-10s %-15s\n" \
        "DOMAIN" \
        "STATUS" \
        "PORT" \
        "SSL EXPIRY"

    printf "%-35s %-10s %-10s %-15s\n" \
        "------" \
        "------" \
        "----" \
        "----------"

    for file in "$NGINX_AVAILABLE"/*; do

        [[ -f "$file" ]] || continue

        DOMAIN=$(basename "$file")

        if [[ "$DOMAIN" == *"$SEARCH"* ]]; then

            PORT=$(get_proxy_port "$DOMAIN")

            if [[ -L "$NGINX_ENABLED/$DOMAIN" ]]; then
                STATUS="ACTIVE"
            else
                STATUS="DISABLED"
            fi

            SSL_EXPIRY=$(get_ssl_expiry "$DOMAIN")

            printf "%-35s %-10s %-10s %-15s\n" \
                "$DOMAIN" \
                "$STATUS" \
                "${PORT:-N/A}" \
                "$SSL_EXPIRY"
        fi
    done

    echo
}

###########################################
# SHOW DETAILS
###########################################

show_details() {

    clear

    if ! select_domain_prompt "Domain (number or name): "; then
        return
    fi
    DOMAIN="$SELECTED_DOMAIN"

    if ! proxy_exists "$DOMAIN"; then
        error "Proxy not found."
        return
    fi

    PORT=$(get_proxy_port "$DOMAIN")

    echo
    echo "Domain : $DOMAIN"
    echo "Port   : $PORT"

    if [[ -L "$NGINX_ENABLED/$DOMAIN" ]]; then
        echo "Status : ACTIVE"
    else
        echo "Status : DISABLED"
    fi

    if certbot certificates 2>/dev/null \
        | grep -q "$DOMAIN"; then
        SSL_EXP=$(get_ssl_expiry "$DOMAIN")
        echo "SSL    : ENABLED (Expires: $SSL_EXP)"
    else
        echo "SSL    : DISABLED"
    fi

    echo
}

###########################################
# ENABLE PROXY
###########################################

enable_proxy() {

    clear

    if ! select_domain_prompt "Domain to enable (number or name): "; then
        return
    fi
    DOMAIN="$SELECTED_DOMAIN"

    if ! proxy_exists "$DOMAIN"; then
        error "Proxy not found."
        return
    fi

    ln -sf \
        "$NGINX_AVAILABLE/$DOMAIN" \
        "$NGINX_ENABLED/$DOMAIN"

    reload_nginx

    success "Proxy enabled."
}

###########################################
# DISABLE PROXY
###########################################

disable_proxy() {

    clear

    if ! select_domain_prompt "Domain to disable (number or name): "; then
        return
    fi
    DOMAIN="$SELECTED_DOMAIN"

    if ! proxy_exists "$DOMAIN"; then
        error "Proxy not found."
        return
    fi

    rm -f "$NGINX_ENABLED/$DOMAIN"

    reload_nginx

    success "Proxy disabled."
}

###########################################
# CHANGE PORT
###########################################

change_port() {

    clear

    if ! select_domain_prompt "Domain (number or name): "; then
        return
    fi
    DOMAIN="$SELECTED_DOMAIN"

    if ! proxy_exists "$DOMAIN"; then
        error "Proxy not found."
        return
    fi

    CURRENT_PORT=$(get_proxy_port "$DOMAIN")

    echo
    echo "Current Port : $CURRENT_PORT"
    echo

    read -p "New Port: " NEW_PORT

    if [[ -z "$NEW_PORT" ]]; then
        error "Port required."
        return
    fi

    if ! validate_port "$NEW_PORT"; then
        error "Invalid port number (must be between 1 and 65535)."
        return
    fi

    cp \
        "$NGINX_AVAILABLE/$DOMAIN" \
        "$BACKUP_DIR/$DOMAIN.bak"

    sed -i \
        "/proxy_pass[[:space:]]/s/:$CURRENT_PORT/:$NEW_PORT/g" \
        "$NGINX_AVAILABLE/$DOMAIN"

    if nginx -t; then

        systemctl reload nginx

        success "Port updated."
        success "$DOMAIN -> localhost:$NEW_PORT"

    else

        mv \
            "$BACKUP_DIR/$DOMAIN.bak" \
            "$NGINX_AVAILABLE/$DOMAIN"

        error "Validation failed. Rollback applied."
    fi
}

###########################################
# CONFIGURE DOMAIN
###########################################

# Every setting offered by the Configure menu, one per line:
#   category | directive | scope | nginx default | example | use case
# Scope: S = server block, L = "location /" block, H = top of the file (http).
# "@" in an example becomes a name unique to the domain.
# To offer another setting, add a line here. Nothing else needs to change.
nginx_catalog() {
    cat <<'EOF'
Upload & body size|client_max_body_size|S|1m|50M|Max upload size. Raise it to fix "413 Request Entity Too Large" (0 = unlimited)
Upload & body size|client_body_buffer_size|S|16k|128k|Memory per request body before it spills to a temp file on disk
Upload & body size|client_header_buffer_size|S|1k|4k|Buffer for normal request headers
Upload & body size|large_client_header_buffers|S|4 8k|4 32k|Raise to fix "400 Request Header Or Cookie Too Large" / "414 URI Too Long"
Timeouts|proxy_connect_timeout|L|60s|10s|How long to wait for the app to accept a connection
Timeouts|proxy_read_timeout|L|60s|300s|Raise to fix "504 Gateway Timeout" on slow APIs, or idle WebSockets dropping
Timeouts|proxy_send_timeout|L|60s|300s|Max gap between two writes while sending the request to the app
Timeouts|client_body_timeout|S|60s|120s|Max gap between two reads of an upload; raise for slow mobile uploads
Timeouts|client_header_timeout|S|60s|15s|Time a client has to send its headers; lower to resist slowloris attacks
Timeouts|send_timeout|S|60s|120s|Max gap between two writes of the response to the client
Timeouts|keepalive_timeout|S|75s|65s|How long idle client connections stay open for reuse
Headers sent to app|proxy_set_header Host|L|$proxy_host|$host|Domain name your app sees
Headers sent to app|proxy_set_header X-Real-IP|L|not sent|$remote_addr|Client IP as a single value
Headers sent to app|proxy_set_header X-Forwarded-For|L|not sent|$proxy_add_x_forwarded_for|Client IP chain; what Express "trust proxy" reads
Headers sent to app|proxy_set_header X-Forwarded-Proto|L|not sent|$scheme|http or https; needed for secure cookies and correct redirects
Headers sent to app|proxy_set_header X-Forwarded-Host|L|not sent|$host|Original host, for apps that build absolute URLs
Headers sent to app|proxy_set_header X-Forwarded-Port|L|not sent|$server_port|Original port
Headers sent to app|proxy_set_header X-Request-ID|L|not sent|$request_id|Unique id per request, to match nginx and app logs
Headers sent to app|proxy_set_header Upgrade|L|not sent|$http_upgrade|WebSocket support (use together with Connection)
Headers sent to app|proxy_set_header Connection|L|close|"upgrade"|WebSocket support (use together with Upgrade)
Headers sent to app|proxy_http_version|L|1.0 or 1.1|1.1|1.1 is required for WebSockets and keepalive to the app
Real client IP|set_real_ip_from|S|none|10.0.0.0/8 172.16.0.0/12|IPs of the load balancer/CDN in front of nginx (space separated). Never trust everyone
Real client IP|real_ip_header|S|X-Real-IP|X-Forwarded-For|Header holding the real client IP (Cloudflare: CF-Connecting-IP)
Real client IP|real_ip_recursive|S|off|on|Skip every trusted proxy in the chain, not only the last one
Buffering & streaming|proxy_buffering|L|on|off|Turn off for Server-Sent Events, AI token streaming and live output
Buffering & streaming|proxy_request_buffering|L|on|off|Turn off to stream big uploads straight to the app
Buffering & streaming|proxy_buffers|L|8 4k or 8 8k|8 16k|Number and size of response buffers per connection. Raise this before proxy_buffer_size
Buffering & streaming|proxy_buffer_size|L|4k or 8k|16k|Raise to fix "upstream sent too big header" (large cookies/JWT). Set proxy_buffers first
Buffering & streaming|proxy_busy_buffers_size|L|8k or 16k|32k|Must be at least proxy_buffer_size and under the total of proxy_buffers
Buffering & streaming|proxy_max_temp_file_size|L|1024m|0|Disk space per buffered response (0 = never write to disk)
Caching|expires|L|off|7d|Browser cache lifetime (7d, max, -1 for no-cache)
Caching|proxy_cache_path|H|none|/var/cache/nginx-@ keys_zone=@:10m max_size=1g inactive=60m|Step 1 of server-side caching: create the cache storage
Caching|proxy_cache|L|off|@|Step 2: use the storage created by proxy_cache_path
Caching|proxy_cache_valid|L|none|200 302 10m|Step 3: which status codes to cache, and for how long
Caching|proxy_cache_bypass|L|none|$http_authorization $cookie_session|Skip the cache for logged-in users
Caching|proxy_no_cache|L|none|$http_authorization $cookie_session|Do not store responses of logged-in users
Caching|proxy_cache_use_stale|L|off|error timeout updating http_502|Serve the old copy while the app is down
Caching|open_file_cache|S|off|max=1000 inactive=20s|Cache file handles; helps busy static sites
Compression|gzip|S|off|on|Compress responses to save bandwidth
Compression|gzip_types|S|text/html|text/css text/plain application/json application/javascript image/svg+xml|Content types to compress (html is always included)
Compression|gzip_comp_level|S|1|5|1 = fastest, 9 = smallest. 4 to 6 is the sweet spot
Compression|gzip_min_length|S|20|1024|Do not compress responses smaller than this many bytes
Compression|gzip_proxied|S|off|any|Also compress when the request came through another proxy/CDN
Compression|gzip_vary|S|off|on|Send "Vary: Accept-Encoding" so CDNs cache correctly
Security & access|allow|S|everyone|203.0.113.5 10.0.0.0/8|ONLY these IPs may open the site, all others get 403 (space separated)
Security & access|deny|S|nobody|198.51.100.7|Block these IPs, all others may enter (replaces the allow list)
Security & access|auth_basic|S|off|"Restricted"|Password prompt. Set auth_basic_user_file first
Security & access|auth_basic_user_file|S|none|/etc/nginx/.htpasswd|Password file; add lines of the form user:$(openssl passwd -apr1)
Security & access|server_tokens|S|on|off|Hide the nginx version in headers and error pages
Security & access|add_header Strict-Transport-Security|S|not sent|"max-age=31536000" always|Force HTTPS in browsers. Only set once SSL works; hard to undo
Security & access|add_header X-Frame-Options|S|not sent|"SAMEORIGIN" always|Stop other sites from embedding yours (clickjacking)
Security & access|add_header X-Content-Type-Options|S|not sent|"nosniff" always|Stop browsers guessing content types
Security & access|add_header Referrer-Policy|S|not sent|"strict-origin-when-cross-origin" always|Limit the referrer sent to other sites
Security & access|add_header Permissions-Policy|S|not sent|"camera=(), microphone=(), geolocation=()" always|Turn off browser features you do not use
Security & access|add_header Content-Security-Policy|S|not sent|"default-src 'self'" always|Limit where scripts/styles load from. Test well, it can break pages
Security & access|add_header Access-Control-Allow-Origin|S|not sent|"https://app.example.com" always|CORS: site allowed to call this API. Skip if your app already sends it
Security & access|proxy_hide_header|L|none|X-Powered-By Server|Response headers of the app to hide (space separated)
Rate limiting|limit_req_zone|H|none|$binary_remote_addr zone=@_req:10m rate=10r/s|Step 1: requests allowed per IP
Rate limiting|limit_req|S|off|zone=@_req burst=20 nodelay|Step 2: turn the request limit on; burst = extra requests tolerated
Rate limiting|limit_req_status|S|503|429|Status code for limited requests
Rate limiting|limit_conn_zone|H|none|$binary_remote_addr zone=@_conn:10m|Step 1: count open connections per IP
Rate limiting|limit_conn|S|off|@_conn 20|Step 2: max open connections per IP
Rate limiting|limit_rate|S|0|1m|Max download speed per connection, in bytes per second
Rate limiting|limit_rate_after|S|0|10m|Full speed for this much data, then apply limit_rate
Logs|access_log|S|/var/log/nginx/access.log|/var/log/nginx/@.access.log|Separate access log for this domain ("off" disables it)
Logs|error_log|S|/var/log/nginx/error.log|/var/log/nginx/@.error.log warn|Separate error log; levels: debug info notice warn error crit
Logs|log_not_found|S|on|off|Stop logging missing files such as favicon.ico
HTTP & TLS|http2|S|off|on|Faster page loads over HTTPS (needs nginx 1.25.1 or newer)
HTTP & TLS|ssl_protocols|S|TLSv1.2 TLSv1.3|TLSv1.2 TLSv1.3|TLS versions to accept
HTTP & TLS|ssl_session_timeout|S|5m|1d|How long clients may resume a TLS session
HTTP & TLS|ssl_session_cache|S|none|shared:@_ssl:10m|Share TLS sessions between workers for faster reconnects
Files & routing|root|S|html|/var/www/site|Folder of a static website
Files & routing|index|S|index.html|index.html index.htm|File served for a folder
Files & routing|try_files|L|none|$uri $uri/ /index.html|SPA fallback. For a real 404 use: $uri $uri/ =404 (static sites only)
Files & routing|error_page|S|none|502 503 504 /50x.html|Custom error page
Files & routing|autoindex|L|off|on|List the files of a folder that has no index
Files & routing|charset|S|off|utf-8|Add the charset to Content-Type
Files & routing|sendfile|S|off|on|Faster static file delivery
Files & routing|proxy_redirect|L|default|http:// https://|Rewrite Location headers when the app redirects to the wrong URL
Files & routing|proxy_intercept_errors|L|off|on|Show nginx error_page instead of the error page of the app
EOF
}

# directive_edit get|set FILE SCOPE KEYS [LINES]
# get: print the value of KEYS. set: remove KEYS (separated by commas), then
# insert LINES; prints the new file. If the directive already lives in
# "location /" or the server block, that place wins over SCOPE: nginx ignores
# inherited values (all headers included) once the inner block defines its own.
# Blocks that only redirect (certbot's port 80 block) are left alone.
# Exit codes: 3 = block not found, 4 = line too unusual to edit safely.
# ponytail: line based, expects "server {" and "location / {" on their own line
directive_edit() {
    MODE="$1" SCOPE="$3" KEYS="$4" LINES_NEW="${5:-}" awk '
    function code(s) {
        gsub(/"[^"]*"/, "q", s); gsub(/\047[^\047]*\047/, "q", s)
        gsub(/\$\{[^}]*\}/, "v", s); sub(/(^|[ \t])#.*/, "", s)
        sub(/^[ \t]+/, "", s); sub(/[ \t\r]+$/, "", s)
        return s
    }
    function flat(s) {
        gsub(/[ \t\r]+/, " ", s); sub(/^ /, "", s)
        return s
    }
    function match_key(s,   k) {
        s = tolower(s)
        for (k = 1; k <= nk; k++) if (index(s, key[k] " ") == 1 || index(s, key[k] ";") == 1) return k
        return 0
    }
    function emit(ind,   j) {
        for (j = 1; j <= nl; j++) print ind new[j]
    }
    BEGIN {
        nk = split(tolower(ENVIRON["KEYS"]), key, ",")
        nl = split(ENVIRON["LINES_NEW"], new, "\n")
        if (ENVIRON["LINES_NEW"] == "") nl = 0
        for (k = 1; k <= nk; k++) { split(key[k], w, " "); fam[w[1]] = 1 }
    }
    { raw[NR] = $0 }
    END {
        depth = 0; b = 0; fresh = 1; inloc = 0; first = 0
        for (i = 1; i <= NR; i++) {
            c = code(raw[i]); f = flat(raw[i])
            if (fresh && c != "") {
                first = i
                if (depth == 0 && c ~ /^server[ \t]*\{$/) { b++; sopen[b] = i }
                if (depth == 1 && b && c ~ /^location[ \t]+\/[ \t]*\{$/) { lopen[b] = i; inloc = 1 }
                if (depth > 0 && c ~ /^(root|proxy_pass|location)[ \t]/) real[b] = 1
                lev[i] = depth == 0 ? "H" : depth == 1 ? "S" : (depth == 2 && inloc) ? "L" : ""
                split(c, w, /[ \t]/)
                if (w[1] in fam) has[b, lev[i]] = 1
            }
            blk[i] = b; stmt[i] = first
            o = gsub(/\{/, "{", c); x = gsub(/\}/, "}", c)
            depth += o - x
            if (depth < 2) inloc = 0
            if (c != "") fresh = (c ~ /[;{}]$/)
        }
        n = 0
        for (j = 1; j <= b; j++) {
            if (!real[j]) continue
            t = ENVIRON["SCOPE"]
            if (t != "H") {
                if (has[j, "L"]) t = "L"
                else if (has[j, "S"]) t = "S"
                if (t == "L" && !(j in lopen)) continue
            }
            at[j] = t; n++
            open[t == "L" ? lopen[j] : sopen[j]] = t
        }
        if (!n) exit 3

        for (i = 1; i <= NR; i++) {
            s = stmt[i]
            k = 0
            if (s && lev[s] != "" && code(raw[i]) != "")
                if (ENVIRON["SCOPE"] == "H" ? lev[s] == "H" : lev[s] == at[blk[s]])
                    k = match_key(flat(raw[s]))
            hit[i] = k
            if (k && code(raw[i]) ~ /;.*[^ \t]/) {
                c = code(raw[i]); sub(/;$/, "", c)
                if (c ~ /[;{}]/) exit 4
            }
        }
        if (ENVIRON["MODE"] == "get") {
            for (i = 1; i <= NR; i++) {
                if (!hit[i]) continue
                if (!got) got = blk[i] + 1
                if (blk[i] + 1 != got) continue
                v = flat(raw[i])
                if (stmt[i] == i) v = substr(v, length(key[hit[i]]) + 2)
                sub(/;[ ]*(#.*)?$/, "", v)
                out = out (out == "" ? "" : " ") v
            }
            if (out != "") print out
            exit 0
        }
        if (ENVIRON["SCOPE"] == "H") emit("")
        for (i = 1; i <= NR; i++) {
            if (hit[i]) continue
            print raw[i]
            if (ENVIRON["SCOPE"] != "H" && i in open) emit(open[i] == "L" ? "        " : "    ")
        }
    }' "$2"
}

# Reject values that would end the directive early. Quoted text may hold anything.
valid_value() {
    local REST
    REST=$(printf '%s' "$1" | sed -e 's/"[^"]*"//g' -e "s/'[^']*'//g" -e 's/\${[^}]*}//g')
    [[ -n "$1" && "$1" != *$'\n'* && ! "$REST" =~ [\;\{\}\#\"\'] ]]
}

# set_directive DOMAIN SCOPE KEYS LINES : edit, test, reload, or roll back
set_directive() {
    local DOMAIN="$1" SCOPE="$2" KEYS="$3" NEW_LINES="$4"
    local FILE="$NGINX_AVAILABLE/$DOMAIN" LE_OPTIONS="/etc/letsencrypt/options-ssl-nginx.conf"
    local NEW OLD RC=0

    # Certbot's shared file already sets these; a second copy fails or is ignored
    if [[ "$KEYS" == ssl_* ]] && grep -q "$LE_OPTIONS" "$FILE" \
        && grep -qE "^[[:space:]]*$KEYS[[:space:]]" "$LE_OPTIONS" 2>/dev/null; then
        error "$KEYS is managed by certbot in $LE_OPTIONS. Change it there."
        return 1
    fi

    NEW=$(mktemp)
    OLD=$(mktemp)
    cp "$FILE" "$OLD"
    directive_edit set "$FILE" "$SCOPE" "$KEYS" "$NEW_LINES" > "$NEW" || RC=$?

    if [[ $RC -ne 0 ]]; then
        rm -f "$NEW" "$OLD"
        case $RC in
            3) error "No suitable 'server {' / 'location / {' block found. Edit $FILE by hand." ;;
            4) error "This setting shares a line with others. Edit $FILE by hand." ;;
            *) error "Could not edit $FILE." ;;
        esac
        return 1
    fi

    # cat keeps the owner, permissions and symlinks of the config file
    cat "$NEW" > "$FILE"

    if ! nginx -t; then
        cat "$OLD" > "$FILE"
        rm -f "$NEW" "$OLD"
        error "Nginx rejected the change (reason above). Previous config restored."
        return 1
    fi
    rm -f "$NEW" "$OLD"

    if [[ ! -L "$NGINX_ENABLED/$DOMAIN" ]]; then
        warning "Saved, but this domain is disabled: nginx checks it only once enabled."
    elif systemctl reload nginx; then
        success "Saved and nginx reloaded."
    else
        warning "Saved, but nginx could not be reloaded."
    fi
}

# Turn one setting and its value into the config lines, then apply them
apply_setting() {
    local DOMAIN="$1" KEY="$2" SCOPE="$3" VALUE="$4"
    local KEYS="$KEY" OUT="" ITEM ITEMS

    case "$KEY" in
        allow|deny) KEYS="allow,deny" ;;
    esac

    if [[ -n "$VALUE" ]]; then
        case "$KEY" in
            allow|deny|set_real_ip_from|proxy_hide_header)
                read -r -a ITEMS <<< "$VALUE"
                for ITEM in "${ITEMS[@]}"; do
                    OUT+="$KEY $ITEM;"$'\n'
                done
                [[ "$KEY" == "allow" ]] && OUT+="deny all;"$'\n'
                OUT="${OUT%$'\n'}"
            ;;
            *) OUT="$KEY $VALUE;" ;;
        esac
    fi

    set_directive "$DOMAIN" "$SCOPE" "$KEYS" "$OUT"
}

# Ask for a value: Enter = cancel, e = example, r = remove
prompt_setting() {
    local DOMAIN="$1" KEY="$2" SCOPE="$3" EXAMPLE="$4" VALUE

    echo
    read -r -p "$KEY (Enter=cancel, e=use example, r=remove): " VALUE || return 0
    VALUE="${VALUE%;}"

    case "$VALUE" in
        "") return 0 ;;
        r)  VALUE="" ;;
        e)  VALUE="$EXAMPLE" ;;
    esac

    if [[ -n "$VALUE" ]] && ! valid_value "$VALUE"; then
        error 'Invalid value. Put text containing ; { } or # inside "double quotes".'
    else
        apply_setting "$DOMAIN" "$KEY" "$SCOPE" "$VALUE" || true
    fi
    pause
}

configure_category() {
    local DOMAIN="$1" CATEGORY="$2"
    local SLUG="${DOMAIN//[^a-zA-Z0-9]/_}"
    local CAT KEY SCOPE DEFAULT EXAMPLE USE CURRENT CHOICE N
    local KEYS SCOPES EXAMPLES

    while true; do
        clear
        info "$DOMAIN > $CATEGORY"
        echo

        KEYS=(); SCOPES=(); EXAMPLES=()
        while IFS='|' read -r CAT KEY SCOPE DEFAULT EXAMPLE USE; do
            [[ "$CAT" == "$CATEGORY" ]] || continue
            EXAMPLE="${EXAMPLE//@/$SLUG}"
            KEYS+=("$KEY"); SCOPES+=("$SCOPE"); EXAMPLES+=("$EXAMPLE")
            CURRENT=$(directive_edit get "$NGINX_AVAILABLE/$DOMAIN" "$SCOPE" "$KEY" || true)

            if [[ -n "$CURRENT" ]]; then
                printf "%2d. %s = ${GREEN}%s${NC}\n" "${#KEYS[@]}" "$KEY" "$CURRENT"
            else
                printf "%2d. %s ${YELLOW}(not set, default: %s)${NC}\n" "${#KEYS[@]}" "$KEY" "$DEFAULT"
            fi
            printf "    Use    : %s\n    Example: %s\n" "$USE" "$EXAMPLE"
        done < <(nginx_catalog)

        echo
        read -r -p "Setting to change (Enter = back): " CHOICE || return 0
        [[ -z "$CHOICE" ]] && return 0

        if [[ "$CHOICE" =~ ^[0-9]{1,3}$ ]] && (( 10#$CHOICE >= 1 && 10#$CHOICE <= ${#KEYS[@]} )); then
            N=$((10#$CHOICE - 1))
            prompt_setting "$DOMAIN" "${KEYS[$N]}" "${SCOPES[$N]}" "${EXAMPLES[$N]}"
        else
            error "Invalid option."
            pause
        fi
    done
}

# Guided setup for a server that sits behind Cloudflare or a load balancer
configure_trust_proxy() {
    local DOMAIN="$1" CHOICE IPS HEADER TLS ITEM ITEMS OUT=""

    clear
    info "Trust Proxy: $DOMAIN"
    echo
    echo "Use this when a CDN or load balancer sits in FRONT of this server, so that"
    echo "logs, rate limits and your app see the visitor's IP and not the proxy's."
    echo "Nginx already sends X-Forwarded-For/Proto to your app; in Express also set"
    echo "app.set('trust proxy', 1), or 2 behind a CDN."
    echo
    echo "1. Cloudflare (downloads its official IP list)"
    echo "2. Other proxy / load balancer"
    echo "3. Stop trusting any proxy"
    echo
    read -r -p "Choice (Enter = back): " CHOICE || return 0

    case "$CHOICE" in
        1)
            HEADER="CF-Connecting-IP"
            if ! IPS=$(curl -fsS --connect-timeout 5 https://www.cloudflare.com/ips-v4 \
                && echo && curl -fsS --connect-timeout 5 https://www.cloudflare.com/ips-v6); then
                error "Could not download the Cloudflare IP list."
                pause
                return 0
            fi
        ;;
        2)
            read -r -p "Proxy IPs or ranges, space separated (e.g. 10.0.0.0/8): " IPS || return 0
            read -r -p "Header with the client IP [X-Forwarded-For]: " HEADER || return 0
            HEADER="${HEADER:-X-Forwarded-For}"
        ;;
        3)
            set_directive "$DOMAIN" S "set_real_ip_from,real_ip_header,real_ip_recursive" "" || true
            warning "If you had set X-Forwarded-Proto to \$http_x_forwarded_proto, set it back to \$scheme."
            pause
            return 0
        ;;
        *) return 0 ;;
    esac

    read -r -a ITEMS <<< "${IPS//$'\n'/ }"
    for ITEM in "${ITEMS[@]}"; do
        if [[ ! "$ITEM" =~ ^[0-9a-fA-F.:]+(/[0-9]+)?$ || "$ITEM" =~ /0+$ ]]; then
            error "Not accepted as a trusted proxy: $ITEM"
            pause
            return 0
        fi
        OUT+="set_real_ip_from $ITEM;"$'\n'
    done

    if [[ -z "$OUT" || ! "$HEADER" =~ ^[A-Za-z0-9-]+$ ]]; then
        error "At least one IP and a valid header name are required."
        pause
        return 0
    fi

    OUT+="real_ip_header $HEADER;"$'\n'"real_ip_recursive on;"

    if set_directive "$DOMAIN" S "set_real_ip_from,real_ip_header,real_ip_recursive" "$OUT"; then
        echo
        echo "If that proxy handles HTTPS and reaches this server over plain HTTP, your app"
        echo "must be told the original protocol, or it may redirect in a loop."
        read -r -p "Pass on the proxy's X-Forwarded-Proto? (y/n) [n]: " TLS || return 0
        if [[ "$TLS" == "y" ]]; then
            apply_setting "$DOMAIN" "proxy_set_header X-Forwarded-Proto" L '$http_x_forwarded_proto' || true
        fi
    fi
    pause
}

# Any nginx directive that is not in the catalog
configure_custom() {
    local DOMAIN="$1" KEY VALUE WHERE SCOPE=S

    clear
    info "Any other nginx directive: $DOMAIN"
    echo "Full list: https://nginx.org/en/docs/dirindex.html"
    echo
    read -r -p "Directive (e.g. proxy_cookie_path): " KEY || return 0
    [[ -z "$KEY" ]] && return 0

    case "$KEY" in
        proxy_set_header|add_header|include|rewrite|set|sub_filter|error_page|proxy_cookie_path|proxy_cookie_domain)
            # These may appear many times, so the first argument is part of the key
            read -r -p "First argument (e.g. the header name): " VALUE || return 0
            if ! valid_value "$VALUE" || [[ "$VALUE" == *[,\ ]* ]]; then
                error "Invalid argument."
                pause
                return 0
            fi
            KEY="$KEY $VALUE"
        ;;
        listen|server_name|server|location|if|proxy_pass|ssl_certificate|ssl_certificate_key)
            error "$KEY is managed by the other menu options (Add Proxy, Change Port, Enable SSL)."
            pause
            return 0
        ;;
        *)
            if [[ ! "$KEY" =~ ^[a-z0-9_]+$ ]]; then
                error "Invalid directive name."
                pause
                return 0
            fi
        ;;
    esac

    echo "Current: $(directive_edit get "$NGINX_AVAILABLE/$DOMAIN" S "$KEY" || true)"
    read -r -p "Where? 1 = whole site, 2 = only 'location /' [1]: " WHERE || return 0
    [[ "$WHERE" == "2" ]] && SCOPE=L

    if [[ "$KEY" == include\ * ]]; then
        read -r -p "Type r to remove, or Enter to add: " VALUE || return 0
        if [[ "$VALUE" == "r" ]]; then
            set_directive "$DOMAIN" "$SCOPE" "$KEY" "" || true
        else
            set_directive "$DOMAIN" "$SCOPE" "$KEY" "$KEY;" || true
        fi
        pause
        return 0
    fi

    prompt_setting "$DOMAIN" "$KEY" "$SCOPE" ""
}

configure_domain() {
    local DOMAIN="${1:-}" CHOICE LINE N
    local CATEGORIES=()

    if [[ -z "$DOMAIN" ]]; then
        clear
        select_domain_prompt "Domain to configure (number or name): " || return 0
        DOMAIN="$SELECTED_DOMAIN"
    fi

    if ! proxy_exists "$DOMAIN"; then
        error "Proxy not found."
        return 0
    fi

    while IFS= read -r LINE; do
        CATEGORIES+=("$LINE")
    done < <(nginx_catalog | awk -F'|' '!seen[$1]++ { print $1 }')

    while true; do
        clear
        info "Configure: $DOMAIN"
        [[ -n "$(get_proxy_port "$DOMAIN")" ]] || warning "Static website: settings about the app/proxy have no effect here."
        echo
        for N in "${!CATEGORIES[@]}"; do
            printf "%2d. %s\n" "$((N + 1))" "${CATEGORIES[$N]}"
        done
        echo
        echo " t. Trust Proxy (behind Cloudflare / a load balancer)"
        echo " c. Any other nginx directive"
        echo " v. View config file"
        echo
        read -r -p "Choice (Enter = back): " CHOICE || return 0

        case "$CHOICE" in
            "") return 0 ;;
            t) configure_trust_proxy "$DOMAIN" ;;
            c) configure_custom "$DOMAIN" ;;
            v) clear; cat "$NGINX_AVAILABLE/$DOMAIN"; echo; pause ;;
            *)
                if [[ "$CHOICE" =~ ^[0-9]{1,3}$ ]] && (( 10#$CHOICE >= 1 && 10#$CHOICE <= ${#CATEGORIES[@]} )); then
                    configure_category "$DOMAIN" "${CATEGORIES[$((10#$CHOICE - 1))]}"
                else
                    error "Invalid option."
                    pause
                fi
            ;;
        esac
    done
}

###########################################
# SSL INSTALL
###########################################

enable_ssl() {

    clear

    if ! select_domain_prompt "Domain for SSL (number or name): "; then
        return
    fi
    DOMAIN="$SELECTED_DOMAIN"

    if ! proxy_exists "$DOMAIN"; then
        error "Proxy not found."
        return
    fi

    if ! command -v certbot >/dev/null; then

        info "Installing certbot..."

        apt update

        apt install -y \
            certbot \
            python3-certbot-nginx
    fi

    echo
    info "Issuing SSL certificate..."
    echo

    certbot \
        --nginx \
        -d "$DOMAIN"

    success "SSL configured."
}

###########################################
# REMOVE SSL
###########################################

remove_ssl() {

    clear

    if ! select_domain_prompt "Domain for SSL removal (number or name): "; then
        return
    fi
    DOMAIN="$SELECTED_DOMAIN"

    echo
    warning "Delete certificate for:"
    echo "$DOMAIN"
    echo

    read -p "Continue? (y/n): " CONFIRM

    [[ "$CONFIRM" != "y" ]] && return

    certbot delete \
        --cert-name "$DOMAIN"

    success "Certificate removed."
}

###########################################
# SSL STATUS
###########################################

ssl_status() {

    clear

    if ! select_domain_prompt "Domain (number or name): "; then
        return
    fi
    DOMAIN="$SELECTED_DOMAIN"

    echo

    if certbot certificates 2>/dev/null \
        | grep -q "$DOMAIN"; then

        success "SSL Enabled"

    else

        error "SSL Not Found"
    fi

    echo
}

###########################################
# RENEW SSL
###########################################

renew_ssl() {

    clear

    if ! command -v certbot >/dev/null; then
        error "Certbot is not installed."
        return
    fi

    info "Renewing certificates..."

    certbot renew

    success "Renew completed."
}

###########################################
# HEALTH CHECK
###########################################

health_check() {

    clear

    if ! select_domain_prompt "Domain for Health Check (number or name): "; then
        return
    fi
    DOMAIN="$SELECTED_DOMAIN"

    if ! proxy_exists "$DOMAIN"; then
        error "Proxy not found."
        return
    fi

    PORT=$(get_proxy_port "$DOMAIN")

    echo

    if [[ -n "$PORT" ]]; then
        info "Checking reverse proxy backend localhost:$PORT"
        echo

        if curl \
            --connect-timeout 3 \
            -s \
            "http://127.0.0.1:$PORT" \
            >/dev/null
        then
            success "Application is responding."
        else
            error "Application is not responding on port $PORT."
        fi
    else
        info "Checking static website configuration..."
        ROOT_PATH=$(grep -E '^\s*root\s+' "$NGINX_AVAILABLE/$DOMAIN" 2>/dev/null | awk '{print $2}' | tr -d ';')
        echo
        if [[ -n "$ROOT_PATH" && -d "$ROOT_PATH" ]]; then
            success "Static root directory exists ($ROOT_PATH)."
        else
            error "Static root directory missing or invalid ($ROOT_PATH)."
        fi

        if curl --connect-timeout 3 -s -H "Host: $DOMAIN" "http://127.0.0.1" >/dev/null; then
            success "Local Nginx response OK."
        else
            warning "Local Nginx did not return success response."
        fi
    fi

    echo
}

###########################################
# DNS CHECK
###########################################

dns_check() {

    clear

    if ! select_domain_prompt "Domain for DNS Check (number or name): "; then
        return
    fi
    DOMAIN="$SELECTED_DOMAIN"

    echo

    DOMAIN_IP=$(dig +short "$DOMAIN" A 2>/dev/null | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' | tail -1)

    SERVER_IP=$(curl -s --connect-timeout 5 https://api.ipify.org)

    echo "Domain IP : ${DOMAIN_IP:-Not resolved}"
    echo "Server IP : ${SERVER_IP:-Unable to get public IP}"
    echo

    if [[ -n "$DOMAIN_IP" && "$DOMAIN_IP" == "$SERVER_IP" ]]; then
        success "DNS is pointing correctly to this server."
    else
        error "DNS does not point to this server."
    fi

    echo
}

###########################################
# DETECT SERVICES
###########################################

detect_services() {

    clear

    echo
    info "Listening Ports"
    echo

    ss -tulpn

    echo
}

###########################################
# VIEW ACCESS LOG
###########################################

view_access_log() {

    clear

    info "Press CTRL+C to stop viewing"
    echo

    tail -f /var/log/nginx/access.log
}

###########################################
# VIEW ERROR LOG
###########################################

view_error_log() {

    clear

    info "Press CTRL+C to stop viewing"
    echo

    tail -f /var/log/nginx/error.log
}

###########################################
# DOMAIN LOGS
###########################################

domain_logs() {

    clear

    if ! select_domain_prompt "Domain for Logs (number or name): "; then
        return
    fi
    DOMAIN="$SELECTED_DOMAIN"

    if ! proxy_exists "$DOMAIN"; then
        error "Proxy not found."
        return
    fi

    ACCESS="/var/log/nginx/${DOMAIN}.access.log"
    ERROR_LOG="/var/log/nginx/${DOMAIN}.error.log"

    echo
    echo "1. Access Log"
    echo "2. Error Log"
    echo

    read -p "Choice: " CHOICE

    case $CHOICE in

        1)

            if [[ -f "$ACCESS" ]]; then
                tail -f "$ACCESS"
            else
                error "Log file not found."
            fi

        ;;

        2)

            if [[ -f "$ERROR_LOG" ]]; then
                tail -f "$ERROR_LOG"
            else
                error "Log file not found."
            fi

        ;;

    esac
}

###########################################
# BACKUP CONFIGS
###########################################

backup_configs() {

    clear

    TIMESTAMP=$(date +"%Y%m%d_%H%M%S")

    FILE="$BACKUP_DIR/nginx_backup_$TIMESTAMP.tar.gz"

    tar \
        -czf "$FILE" \
        /etc/nginx/sites-available \
        /etc/nginx/sites-enabled \
        /etc/letsencrypt \
        >/dev/null 2>&1

    success "Backup created:"
    echo "$FILE"

    echo
}

###########################################
# RESTORE BACKUP
###########################################

restore_backup() {

    clear

    echo
    info "Available Backups"
    echo

    ls -lh "$BACKUP_DIR"

    echo

    read -p "Backup filename: " FILE

    if [[ ! -f "$BACKUP_DIR/$FILE" ]]; then
        error "Backup not found."
        return
    fi

    echo
    warning "This will overwrite current configs."
    echo

    read -p "Continue? (y/n): " CONFIRM

    [[ "$CONFIRM" != "y" ]] && return

    tar \
        -xzf "$BACKUP_DIR/$FILE" \
        -C /

    reload_nginx

    success "Restore completed."
}

###########################################
# LIST BACKUPS
###########################################

list_backups() {

    clear

    echo
    info "Available Backups"
    echo

    ls -lh "$BACKUP_DIR"

    echo
}

###########################################
# ORACLE CLOUD FIREWALL FIX
###########################################

fix_oracle_firewall() {

    clear

    echo "Fix Oracle Cloud / OS Firewall (Open Ports 80 & 443)"
    echo

    info "Applying iptables rules to open HTTP (80) & HTTPS (443)..."

    if command -v iptables >/dev/null; then
        iptables -I INPUT 6 -m state --state NEW -p tcp --dport 80 -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport 80 -j ACCEPT
        iptables -I INPUT 6 -m state --state NEW -p tcp --dport 443 -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport 443 -j ACCEPT

        if command -v apt >/dev/null; then
            info "Ensuring netfilter-persistent is installed to keep rules after reboot..."
            DEBIAN_FRONTEND=noninteractive apt update -qq 2>/dev/null || true
            DEBIAN_FRONTEND=noninteractive apt install -y iptables-persistent netfilter-persistent >/dev/null 2>&1 || true
        fi

        if command -v netfilter-persistent >/dev/null; then
            netfilter-persistent save >/dev/null 2>&1 || true
        fi

        success "iptables rules applied and saved."
    fi

    if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q "active"; then
        info "Configuring UFW firewall..."
        ufw allow 80/tcp >/dev/null 2>&1
        ufw allow 443/tcp >/dev/null 2>&1
        success "UFW rules added for ports 80 & 443."
    fi

    echo
    warning "Note: Make sure to also allow ports 80 & 443 in your Oracle Cloud Console Ingress Security Rules!"
    echo
}


###########################################
# DASHBOARD
###########################################

dashboard() {

    TOTAL=$(find "$NGINX_AVAILABLE" \
        -maxdepth 1 \
        -type f \
        | wc -l)

    ACTIVE=$(find "$NGINX_ENABLED" \
        -maxdepth 1 \
        -type l \
        | wc -l)

    DISABLED=$((TOTAL - ACTIVE))

    clear

    echo
    echo "=================================================="
    echo "               Proxy Manager V2"
    echo "=================================================="
    echo

    echo "Total Proxies : $TOTAL"
    echo "Active        : $ACTIVE"
    echo "Disabled      : $DISABLED"

    if systemctl is-active --quiet nginx; then
        echo "Nginx Status  : RUNNING"
    else
        echo "Nginx Status  : STOPPED"
    fi

    echo
}

###########################################
# MAIN MENU
###########################################

main_menu() {

    echo "1.  Add Proxy"
    echo "2.  Add Static Website"
    echo "3.  Delete Proxy"
    echo "4.  List Proxies"
    echo "5.  Search Proxy"
    echo "6.  Show Proxy Details"
    echo
    echo "7.  Enable Proxy"
    echo "8.  Disable Proxy"
    echo "9.  Change Port"
    echo
    echo "10. Enable SSL"
    echo "11. Remove SSL"
    echo "12. SSL Status"
    echo "13. Renew SSL"
    echo
    echo "14. Health Check"
    echo "15. DNS Check"
    echo "16. Detect Running Services"
    echo
    echo "17. View Access Log"
    echo "18. View Error Log"
    echo "19. Domain Logs"
    echo
    echo "20. Backup Configs"
    echo "21. Restore Backup"
    echo "22. List Backups"
    echo
    echo "23. Nginx Status"
    echo "24. Reload Nginx"
    echo "25. Fix Oracle Cloud Firewall (Open Ports 80/443)"
    echo
    echo "26. Configure Domain (upload size, timeouts, trust proxy, headers, cache...)"
    echo
    echo "27. Exit"
    echo

    read -p "Select option: " OPTION
}

###########################################
# APPLICATION LOOP
###########################################

run_application() {

    while true
    do

        dashboard

        main_menu

        case $OPTION in

            1)
                add_proxy
                pause
            ;;

            2)
                add_static_website
                pause
            ;;

            3)
                delete_proxy
                pause
            ;;

            4)
                list_proxies
                pause
            ;;

            5)
                search_proxy
                pause
            ;;

            6)
                show_details
                pause
            ;;

            7)
                enable_proxy
                pause
            ;;

            8)
                disable_proxy
                pause
            ;;

            9)
                change_port
                pause
            ;;

            10)
                enable_ssl
                pause
            ;;

            11)
                remove_ssl
                pause
            ;;

            12)
                ssl_status
                pause
            ;;

            13)
                renew_ssl
                pause
            ;;

            14)
                health_check
                pause
            ;;

            15)
                dns_check
                pause
            ;;

            16)
                detect_services
                pause
            ;;

            17)
                view_access_log
            ;;

            18)
                view_error_log
            ;;

            19)
                domain_logs
            ;;

            20)
                backup_configs
                pause
            ;;

            21)
                restore_backup
                pause
            ;;

            22)
                list_backups
                pause
            ;;

            23)
                nginx_status
                pause
            ;;

            24)
                reload_nginx
                pause
            ;;

            25)
                fix_oracle_firewall
                pause
            ;;

            26)
                configure_domain
                pause
            ;;

            27)

                clear

                success "Goodbye."

                exit 0

            ;;

            *)

                error "Invalid option."
                pause

            ;;

        esac

    done
}

###########################################
# ENTRY POINT
###########################################

# Sourcing the file (as the test does) only loads the functions
if [[ "${BASH_SOURCE[0]:-$0}" == "$0" ]]; then

    require_root

    # Create base and backup directories
    mkdir -p "$BASE_DIR"
    mkdir -p "$BACKUP_DIR"

    install_dependencies
    run_application
fi
