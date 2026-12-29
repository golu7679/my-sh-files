#!/bin/bash
# mongodb-replica-create.sh - single node MongoDB replica set in Docker.
# Asks for every setting; press Enter to keep the value in [brackets].
# Skip the questions with -y, and preset any value from the environment:
#   PORT=27020 NAME=mongo2 VOLUME=mongo2-data ./mongodb-replica-create.sh -y

NAME="${NAME:-mongodb}"
PORT="${PORT:-27019}"
IMAGE="${IMAGE:-mongo:latest}"
REPLSET="${REPLSET:-rs0}"
BIND="${BIND:-0.0.0.0}"
VOLUME="${VOLUME:-}"
RESTART="${RESTART:-no}"
MEMORY="${MEMORY:-}"
CACHE_GB="${CACHE_GB:-}"

# ask VARIABLE "use case"
ask() {
    local answer
    printf '\n%s\n' "$2"
    read -r -p "$1 [${!1:-none}]: " answer
    [ -n "$answer" ] && printf -v "$1" '%s' "$answer"
}

if [ "${1:-}" != "-y" ]; then
    ask NAME     "Container name. Use another one to run several databases."
    ask PORT     "Port on this machine."
    ask IMAGE    "Docker image. Pin a version (mongo:7) to match production."
    ask REPLSET  "Replica set name. Needed for transactions and change streams."
    ask BIND     "Address to listen on. 127.0.0.1 = this machine only, 0.0.0.0 = whole network (there is NO password)."
    ask VOLUME   "Docker volume or folder for the data. With 'none' the data is lost when the container is removed."
    ask RESTART  "Restart policy: no, on-failure, unless-stopped (starts again after a reboot), always."
    ask MEMORY   "Memory limit of the container, e.g. 1g."
    ask CACHE_GB "WiredTiger cache in GB, e.g. 0.5. Keep it to about half of the memory limit."
fi

if ! [[ "$PORT" =~ ^[0-9]{1,5}$ && "$REPLSET" =~ ^[A-Za-z0-9_-]+$ ]]; then
    echo "❌ Invalid port or replica set name."
    exit 1
fi

DOCKER_ARGS=(--name "$NAME" -p "$BIND:$PORT:27017" --restart "$RESTART")
[ -n "$VOLUME" ] && DOCKER_ARGS+=(-v "$VOLUME:/data/db")
[ -n "$MEMORY" ] && DOCKER_ARGS+=(--memory "$MEMORY")

MONGO_ARGS=(--replSet "$REPLSET" --bind_ip_all)
[ -n "$CACHE_GB" ] && MONGO_ARGS+=(--wiredTigerCacheSizeGB "$CACHE_GB")

docker run -d "${DOCKER_ARGS[@]}" "$IMAGE" "${MONGO_ARGS[@]}" || exit 1

echo "Waiting for MongoDB..."
for _ in {1..30}; do
    docker exec "$NAME" mongosh --quiet --eval "db.adminCommand('ping')" >/dev/null 2>&1 && READY=yes && break
    sleep 1
done
if [ -z "${READY:-}" ]; then
    echo "❌ MongoDB did not start. See: docker logs $NAME"
    exit 1
fi

# A reused volume already has its replica set
docker exec "$NAME" mongosh --quiet --eval "
try { rs.status(); print('Replica set already exists.') }
catch (e) {
  if (e.codeName !== 'NotYetInitialized') throw e;
  rs.initiate({_id: '$REPLSET', members: [{_id: 0, host: 'localhost:27017'}]})
}" || exit 1

echo
echo "✅ Ready"
echo "Shell       : mongodb://localhost:$PORT/?directConnection=true"
echo "Application : mongodb://localhost:$PORT/db_name_will_be_here?directConnection=true"
