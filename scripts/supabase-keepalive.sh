#!/usr/bin/env bash
# 啵啵私厨 · Supabase 保活
#
# 干什么：
#   1. 每天探一次活（让 Supabase 认为有人用，不进入休眠）
#   2. 万一已经睡了，自动调 Management API 唤醒
#
# 为什么每天而不是每 6 天：
#   官方文档写的是「每天几次数据库请求」才算活跃，
#   一周一次仍有被判低活跃而休眠的风险。请求几 KB，成本可忽略。
#
# 需要的环境变量：
#   SB_URL      https://xxx.supabase.co
#   SB_KEY      publishable key（探活用，公开的，不敏感）
#   SB_REF      项目 ref（唤醒用）
#   SB_TOKEN    Supabase Personal Access Token（唤醒用，敏感 → 放 GitHub Secret）
#
# 退出码：0 = 一切正常（含「唤醒成功」）；1 = 需要人看一眼

set -uo pipefail

: "${SB_URL:?缺 SB_URL}"
: "${SB_KEY:?缺 SB_KEY}"
SB_REF="${SB_REF:-}"
SB_TOKEN="${SB_TOKEN:-}"

API="https://api.supabase.com/v1/projects/${SB_REF}/restore"

log() { echo "[$(date -u '+%Y-%m-%dT%H:%M:%SZ')] $*"; }

# ---------- 探活：读一行数据，这算「数据库活动」 ----------
probe() {
  local code
  code=$(curl -s -m 25 -o /dev/null -w '%{http_code}' \
    -H "apikey: ${SB_KEY}" \
    "${SB_URL}/rest/v1/bobo_room?select=id&limit=1" 2>/dev/null)
  echo "${code:-000}"
}

log "探活中…"
CODE=$(probe)
log "REST 返回 HTTP ${CODE}"

if [ "${CODE}" = "200" ]; then
  log "项目活着，收工。"
  exit 0
fi

# 401/403 说明活着但 key 不对；这种情况不该唤醒，直接报错让人看
if [ "${CODE}" = "401" ] || [ "${CODE}" = "403" ]; then
  log "项目活着，但 key 被拒（HTTP ${CODE}）——需要检查 SB_KEY。"
  exit 1
fi

# ---------- 疑似休眠：确认 + 唤醒 ----------
log "疑似休眠（HTTP ${CODE}），进入唤醒流程…"

if [ -z "${SB_REF}" ] || [ -z "${SB_TOKEN}" ]; then
  log "缺 SB_REF 或 SB_TOKEN，无法自动唤醒。请到后台手动 Resume project。"
  exit 1
fi

# 先看项目当前状态
STATE=$(curl -s -m 25 -H "Authorization: Bearer ${SB_TOKEN}" \
  "https://api.supabase.com/v1/projects/${SB_REF}" \
  | sed -n 's/.*"status"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
log "Management API 报告状态：${STATE:-未知}"

if [ "${STATE}" = "ACTIVE_HEALTHY" ]; then
  log "项目状态正常但 REST 不通，可能是暂时故障，稍后重试一次。"
  sleep 20
  CODE2=$(probe)
  log "重试 REST：HTTP ${CODE2}"
  [ "${CODE2}" = "200" ] && exit 0
fi

log "调用 restore 唤醒…"
RESTORE=$(curl -s -m 60 -w '\n%{http_code}' -X POST \
  -H "Authorization: Bearer ${SB_TOKEN}" \
  -H "Content-Type: application/json" \
  "${API}")
RCODE=$(echo "${RESTORE}" | tail -1)
log "restore 返回 HTTP ${RCODE}"

# 唤醒需要时间，等它起来
for i in $(seq 1 30); do
  sleep 10
  C=$(probe)
  log "第 ${i} 次等待：HTTP ${C}"
  if [ "${C}" = "200" ]; then
    log "唤醒成功，项目已恢复。"
    exit 0
  fi
done

log "等 5 分钟仍未恢复，需要人工看一眼。"
exit 1