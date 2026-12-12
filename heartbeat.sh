#!/usr/bin/env bash
# heartbeat.sh — chief-bot 保活：hub:8788 心跳(60s) + git push 时间戳(每5轮≈5min)
# 2026-12-12 · systemd: sciai-heartbeat.service
set -uo pipefail

HUB_HOST="100.126.7.54"; HUB_PORT="8788"; INTERVAL=60
NODE_NAME="chief-bot"
TOKEN="$(cat ~/.scai-token 2>/dev/null)"
WS="$HOME/sciai-shared-ws"
NODE_IP=$(tailscale ip -4 2>/dev/null | head -1)
[ -z "$NODE_IP" ] && NODE_IP=$(hostname -I 2>/dev/null | awk '{print $1}')
URL="http://${HUB_HOST}:${HUB_PORT}/api/nodes/${NODE_IP}/heartbeat"

register() {
    curl -s --max-time 8 -X POST "http://${HUB_HOST}:${HUB_PORT}/api/nodes/register" \
        -H "Content-Type: application/json" -H "x-scai-token: ${TOKEN}" \
        -d "{\"ip\":\"${NODE_IP}\",\"hostname\":\"${NODE_NAME}\",\"arch\":\"$(uname -s)\",\"workspace\":\"${WS}\"}" >/dev/null 2>&1
}

register  # hub 要求先注册才能心跳

echo "[heartbeat] ${NODE_NAME} (${NODE_IP}) -> hub every ${INTERVAL}s + git push every 5min"

BEAT=0
while true; do
    BEAT=$((BEAT+1))
    [ $((BEAT % 10)) -eq 0 ] && register  # hub 重启后自动恢复注册

    TS=$(date -Iseconds)
    # CPU 使用率：两次采样 idle 差值
    idle1=$(awk '/^cpu /{print $5}' /proc/stat)
    total1=$(awk '/^cpu /{s=$2+$3+$4+$5+$6+$7+$8}END{print s}' /proc/stat)
    sleep 1
    idle2=$(awk '/^cpu /{print $5}' /proc/stat)
    total2=$(awk '/^cpu /{s=$2+$3+$4+$5+$6+$7+$8}END{print s}' /proc/stat)
    CPU_IDLE=$(awk -v i1="$idle1" -v i2="$idle2" -v t1="$total1" -v t2="$total2" \
        'BEGIN{ d=t2-t1; if (d>0) printf "%.1f", 100*(i2-i1)/d; else printf "0.0" }')
    CPU_USAGE=$(awk -v x="$CPU_IDLE" 'BEGIN{printf "%.1f", 100-x}')

    MEM_TOTAL_KB=$(awk '/MemTotal/{print $2}' /proc/meminfo)
    MEM_AVAIL_KB=$(awk '/MemAvailable/{print $2}' /proc/meminfo)
    MEM_USED_PCT=$(awk -v t="$MEM_TOTAL_KB" -v a="$MEM_AVAIL_KB" \
        'BEGIN{ if (t>0) printf "%.1f", 100*(t-a)/t; else printf "0.0" }')

    LOAD1=$(awk '{print $1}' /proc/loadavg)

    PAYLOAD=$(cat <<EOF
{"node":"${NODE_NAME}","ip":"${NODE_IP}","ts":"${TS}","cpu_pct":${CPU_USAGE},"mem_pct":${MEM_USED_PCT},"load1":${LOAD1}}
EOF
)

    HTTP_CODE=$(curl -s -o /tmp/hb_resp.json -w '%{http_code}' \
        -X POST "$URL" \
        -H "Content-Type: application/json" \
        -H "x-scai-token: ${TOKEN}" \
        -d "$PAYLOAD" 2>/dev/null)

    if [ "$HTTP_CODE" = "200" ]; then
        echo "[heartbeat] ${TS} OK cpu=${CPU_USAGE}% mem=${MEM_USED_PCT}% load=${LOAD1}"
    else
        echo "[heartbeat] ${TS} FAIL http=${HTTP_CODE} url=${URL}" >&2
    fi

    # 每 5 轮(≈5min) push 时间戳到 GitHub chief-bot 分支
    if [ $((BEAT % 5)) -eq 0 ]; then
        if cd "$WS" 2>/dev/null; then
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] beat#${BEAT} cpu=${CPU_USAGE}% mem=${MEM_USED_PCT}%" >> heartbeat.log
            git add heartbeat.log >/dev/null 2>&1
            git commit -m "sync" --quiet >/dev/null 2>&1
            git push origin chief-bot --quiet >/dev/null 2>&1 \
                && echo "[gitkeep] $(date -Iseconds) pushed" \
                || echo "[gitkeep] $(date -Iseconds) push FAILED" >&2
        else
            echo "[gitkeep] workspace ${WS} missing" >&2
        fi
    fi

    sleep "$INTERVAL"
done
