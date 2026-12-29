#!/bin/bash
# adb_reverse.sh - let Android devices reach servers on this computer.
#
# Usage: ./adb_reverse.sh [PORT | DEVICE_PORT:COMPUTER_PORT]...
#   ./adb_reverse.sh                 Asks for the ports (default 8000 8081)
#   ./adb_reverse.sh 3000 8081       Same port on both sides
#   ./adb_reverse.sh 8000:3000       localhost:8000 on the device = port 3000 here

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  sed -n '2,7s/^# \{0,1\}//p' "$0"
  exit 0
fi

echo "Fetching connected devices info..."

# Get list of connected device serial numbers
device_list=$(adb devices | grep -w "device" | cut -f1)

if [ -z "$device_list" ]; then
  echo "No devices connected."
  exit 1
fi

# Build a list of device details
device_options=()
device_serials=()

index=1
# Save current IFS and set to newline to handle serials with spaces
OLDIFS=$IFS
IFS=$'\n'

for serial in $(adb devices | grep -w "device" | cut -f1); do
  if [ -z "$serial" ]; then continue; fi
  
  # Restore IFS for commands inside the loop
  IFS=$OLDIFS
  
  model=$(adb -s "$serial" shell getprop ro.product.model | tr -d '\r')
  name=$(adb -s "$serial" shell getprop ro.product.name | tr -d '\r')
  manufacturer=$(adb -s "$serial" shell getprop ro.product.manufacturer | tr -d '\r')
  
  device_string="$manufacturer $model ($name) - [$serial]"
  device_options+=("$device_string")
  device_serials+=("$serial")
  echo "$index) $device_string"
  ((index++))
  
  # Set IFS back to newline for the next iteration
  IFS=$'\n'
done
IFS=$OLDIFS

# Ask for multiple device selection
echo ""
echo "Enter the numbers of the devices to reverse ports (e.g. 1 2 3, or 'all'):"
read -r -a selections
if [ "${selections[0]}" = "all" ]; then
  selections=($(seq 1 ${#device_serials[@]}))
fi

ports=("$@")
if [ ${#ports[@]} -eq 0 ]; then
  echo ""
  echo "Ports to reverse. Metro uses 8081; DEVICE:COMPUTER maps different ports (8000:3000)."
  echo "Type 'clear' to remove all reversed ports instead."
  read -r -p "Ports [8000 8081]: " -a ports
  [ ${#ports[@]} -eq 0 ] && ports=(8000 8081)
fi

for port in "${ports[@]}"; do
  if [ "$port" != "clear" ] && ! [[ "$port" =~ ^[0-9]{1,5}(:[0-9]{1,5})?$ ]]; then
    echo "Invalid port: $port"
    exit 1
  fi
done

for num in "${selections[@]}"; do
  if [[ "$num" =~ ^[0-9]+$ ]] && (( num >= 1 && num <= ${#device_serials[@]} )); then
    index=$((num - 1))
    selected_serial="${device_serials[$index]}"
    selected_device="${device_options[$index]}"

    echo ""
    echo "You selected: $selected_device"
    echo "Reversing ports on $selected_serial..."

    for port in "${ports[@]}"; do
      if [ "$port" = "clear" ]; then
        adb -s "$selected_serial" reverse --remove-all
      else
        adb -s "$selected_serial" reverse "tcp:${port%%:*}" "tcp:${port##*:}"
      fi
    done

    echo "Active on $selected_serial:"
    adb -s "$selected_serial" reverse --list
  else
    echo "Invalid selection: $num"
  fi
done
