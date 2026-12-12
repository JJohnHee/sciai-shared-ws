#!/usr/bin/env bash
# deploy.sh — 在 chief-bot 上执行（ssh -p 2222 user@100.112.84.75 'bash -s' < deploy.sh）
# 幂等：重复跑无副作用
set -euo pipefail

TOKEN="f745f58c95bbe66395ca47e47176d3db548fd583c9b7be5fa7532040fa6f6fc9"

# 1) hub token
umask 077
printf '%s' "$TOKEN" > ~/.scai-token

# 2) git 身份 + deploy key
git config --global user.name "chief-bot"
git config --global user.email "chief-bot@freepi.local"
git config --global core.sshCommand "ssh -i $HOME/.ssh/id_chief_ed25519 -o StrictHostKeyChecking=accept-new -o BatchMode=yes"

# 3) clone 仓库 + 建 chief-bot 分支
if [ ! -d "$HOME/sciai-shared-ws/.git" ]; then
    rm -rf "$HOME/sciai-shared-ws"
    git clone -q git@github.com:JJohnHee/sciai-shared-ws.git "$HOME/sciai-shared-ws"
fi
cd "$HOME/sciai-shared-ws"
git fetch -q origin
if git show-ref --verify --quiet refs/remotes/origin/chief-bot; then
    git checkout -q -B chief-bot origin/chief-bot
    git reset -q --hard origin/chief-bot
else
    git checkout -q -B chief-bot origin/main
fi
git push -q -u origin chief-bot 2>&1 | tail -1 || true

# 4) heartbeat.sh
install -m 755 /dev/stdin "$HOME/heartbeat.sh" <<'HB'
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
HB

# 5) systemd unit
sudo tee /etc/systemd/system/sciai-heartbeat.service >/dev/null <<'UNIT'
[Unit]
Description=sciai heartbeat (hub 8788 + git keepalive)
After=network-online.target sshd-2222.service
Wants=network-online.target

[Service]
Type=simple
User=user
ExecStart=/home/user/heartbeat.sh
Restart=always
RestartSec=30

[Install]
WantedBy=multi-user.target
UNIT

sudo systemctl daemon-reload
sudo systemctl enable --now sciai-heartbeat.service
sleep 3
systemctl is-active sciai-heartbeat.service
echo "=== DEPLOY OK ==="
