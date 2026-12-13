#!/usr/bin/env bash
# heartbeat.sh — chief-bot 保活 v2
# 核心改动：① GitHub 脉冲每60s(必成功,不依赖oneyear) ② hub心跳尽力(超时保护) ③ git push 每2min(卡死在5min阈值下)
set -uo pipefail
HUB_HOST="100.126.7.54"; HUB_PORT="8788"; INTERVAL=60
NODE_NAME="chief-bot"
TOKEN="$(cat ~/.scai-token 2>/dev/null)"
WS="$HOME/sciai-shared-ws"
PULSE_URL="https://raw.githubusercontent.com/JJohnHee/sciai-shared-ws/keepalive/keepalive-deploy.sh"
NODE_IP=$(tailscale ip -4 2>/dev/null | head -1)
[ -z "$NODE_IP" ] && NODE_IP=$(hostname -I 2>/dev/null | awk '{print $1}')
URL="http://${HUB_HOST}:${HUB_PORT}/api/nodes/${NODE_IP}/heartbeat"

register() {
  curl -s --connect-timeout 5 --max-time 8 -X POST "http://${HUB_HOST}:${HUB_PORT}/api/nodes/register" \
    -H "Content-Type: application/json" -H "x-scai-token: ${TOKEN}" \
    -d "{\"ip\":\"${NODE_IP}\",\"hostname\":\"${NODE_NAME}\",\"arch\":\"$(uname -s)\",\"workspace\":\"${WS}\"}" >/dev/null 2>&1
}
register

BEAT=0
while true; do
  BEAT=$((BEAT+1))
  [ $((BEAT % 10)) -eq 0 ] && register
  TS=$(date -Iseconds)
  PULSE=$(curl -s -m 10 -o /dev/null -w '%{http_code}' "$PULSE_URL" 2>/dev/null)
  HUB=$(curl -s --connect-timeout 5 --max-time 10 -o /dev/null -w '%{http_code}' \
        -X POST "$URL" -H "Content-Type: application/json" -H "x-scai-token: ${TOKEN}" \
        -d "{\"node\":\"${NODE_NAME}\",\"ip\":\"${NODE_IP}\",\"ts\":\"${TS}\"}" 2>/dev/null)
  echo "[heartbeat] ${TS} beat#${BEAT} pulse=${PULSE} hub=${HUB}"
  if [ $((BEAT % 2)) -eq 0 ]; then
    if cd "$WS" 2>/dev/null; then
      echo "[$(date '+%Y-%m-%d %H:%M:%S')] beat#${BEAT} pulse=${PULSE} hub=${HUB}" >> heartbeat.log
      git add heartbeat.log >/dev/null 2>&1
      git commit -m "sync" --quiet >/dev/null 2>&1
      timeout 30 git push origin chief-bot --quiet >/dev/null 2>&1 \
        && echo "[gitkeep] ${TS} pushed" || echo "[gitkeep] ${TS} push FAILED" >&2
    fi
  fi
  sleep "$INTERVAL"
done
