#!/usr/bin/env bash
# Benchmark: run a dedicated server + N simulated headless clients, and report
# the server's CPU, RSS and message throughput.
set -u

GODOT="/home/bozhidar/.local/bin/godot"
PROJ="/home/bozhidar/projects/nomads_horizon"
N="${1:-200}"
DURATION="${2:-30}"
LOG_DIR="$(mktemp -d /tmp/nh_bench.XXXXXX)"
SERVER_LOG="$LOG_DIR/server.log"

cleanup() {
  [ -n "${SERVER_PID:-}" ] && kill "$SERVER_PID" 2>/dev/null
  [ -n "${CLIENT_PIDS:-}" ] && kill $CLIENT_PIDS 2>/dev/null
  pkill -f "load_client.tscn" 2>/dev/null
  pkill -f "server_main.tscn" 2>/dev/null
}
trap cleanup EXIT

echo "=== Starting dedicated server (BENCH=1) ==="
BENCH=1 "$GODOT" --headless --path "$PROJ" res://scenes/server_main.tscn > "$SERVER_LOG" 2>&1 &
SERVER_PID=$!

# Wait for the server to listen.
for i in $(seq 1 40); do
  grep -q "listening on port" "$SERVER_LOG" 2>/dev/null && break
  sleep 0.25
done
echo "Server PID: $SERVER_PID"

echo "=== Spawning $N headless clients ==="
CLIENT_PIDS=""
for i in $(seq 1 "$N"); do
  "$GODOT" --headless --path "$PROJ" res://benchmark/load_client.tscn > /dev/null 2>&1 &
  CLIENT_PIDS="$CLIENT_PIDS $!"
  # Stagger slightly so the initial join storm doesn't stack all at once.
  if [ $((i % 10)) -eq 0 ]; then sleep 0.1; fi
done

echo "=== Benchmarking for ${DURATION}s ==="
sleep "$DURATION"

# Sample server resource usage.
echo "=== Server resource usage ==="
ps -o pid=,%cpu=,%mem=,rss=,vsz=,etime= -p "$SERVER_PID" 2>/dev/null | awk '
  BEGIN { print "PID  %CPU  %MEM  RSS(KB)  VSZ(KB)  ELAPSED" }
  { printf "%s  %s  %s  %s  %s  %s\n", $1, $2, $3, $4, $5, $6 }'

echo ""
echo "=== Server benchmark log (message throughput) ==="
grep "\[BENCH\]" "$SERVER_LOG" | tail -20

echo ""
echo "=== Connected peers (last report) ==="
grep "\[BENCH\]" "$SERVER_LOG" | tail -1

echo ""
echo "Logs kept at: $LOG_DIR"
