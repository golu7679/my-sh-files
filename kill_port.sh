#!/bin/bash
# kill_port.sh - see and stop what is listening on a port.
#
# Usage: ./kill_port.sh [options] [PORT...]
#   (no port)   List all listening ports and ask which to free
#   -s SIGNAL   Signal to send (default KILL)
#                 TERM = ask politely, lets databases and servers clean up
#                 INT  = same as Ctrl+C
#                 KILL = force, cannot be ignored
#   -y          Do not ask for confirmation
#   -l          Only list, kill nothing
# Examples: ./kill_port.sh 3000 8080
#           ./kill_port.sh -y -s TERM 5432

SIGNAL=KILL
YES=no
LIST=no

usage() { sed -n '2,14s/^# \{0,1\}//p' "$0"; }

while getopts "s:ylh" opt; do
    case "$opt" in
        s) SIGNAL="$OPTARG" ;;
        y) YES=yes ;;
        l) LIST=yes ;;
        h) usage; exit 0 ;;
        *) usage; exit 1 ;;
    esac
done
shift $((OPTIND - 1))

case "$SIGNAL" in
    TERM|INT|KILL|HUP|QUIT) ;;
    *) echo "❌ Unknown signal: $SIGNAL (use TERM, INT, KILL, HUP or QUIT)"; exit 1 ;;
esac

PORTS=("$@")
if [ ${#PORTS[@]} -eq 0 ]; then
    lsof -iTCP -sTCP:LISTEN -n -P
    [ "$LIST" = yes ] && exit 0
    echo
    read -r -p "Port(s) to free, space separated (Enter = quit): " -a PORTS
fi

for PORT in "${PORTS[@]}"; do
    echo
    if ! [[ "$PORT" =~ ^[0-9]{1,5}$ ]]; then
        echo "❌ Invalid port: $PORT"
        continue
    fi

    # LISTEN only: otherwise browsers connected to the port are killed too
    PIDS=$(lsof -tiTCP:"$PORT" -sTCP:LISTEN)
    if [ -z "$PIDS" ]; then
        echo "✅ Port $PORT is AVAILABLE"
        continue
    fi

    echo "❌ Port $PORT is currently IN USE"
    lsof -nP -iTCP:"$PORT" -sTCP:LISTEN
    [ "$LIST" = yes ] && continue

    if [ "$YES" = no ]; then
        read -r -p "Send $SIGNAL to this process? (y/n): " choice
        case "$choice" in
            y|Y) ;;
            *) echo "Process left running."; continue ;;
        esac
    fi

    # shellcheck disable=SC2086 # one PID per word
    if kill -s "$SIGNAL" $PIDS; then
        echo "✅ Sent $SIGNAL to the process on port $PORT."
    else
        echo "❌ Could not stop it. Try again with sudo."
    fi
done
