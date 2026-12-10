#!/usr/bin/env bash
# 啵啵私厨 · 保活半月报
#
# 干什么：查最近 15 天的保活记录，汇总成一句话发飞书。
#   一切正常 → 一条简短「正常」
#   有失败/漏跑 → 明确写出来，并给出该做什么
#
# 为什么叫「半月报」而不是等出问题才说：
#   用户要求「每半个月告诉我一次」，正常也要报，让他心里有数。
#
# 需要的环境变量：
#   GH_TOKEN     GitHub token（读 Actions 运行记录）
#   FEISHU_APP_ID / FEISHU_APP_SECRET / FEISHU_OPEN_ID   发消息用
#   REPO         仓库，默认 choii9/bobo-kitchen

set -uo pipefail

REPO="${REPO:-choii9/bobo-kitchen}"
WORKFLOW="supabase-keepalive.yml"

log() { echo "[$(date -u '+%H:%M:%S')] $*"; }

# ---------- 1. 拉最近 15 天的运行记录 ----------
SINCE=$(date -u -d '15 days ago' '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null \
        || date -u -v-15d '+%Y-%m-%dT%H:%M:%SZ')
log "统计区间：${SINCE} 至今"

RUNS_JSON=$(curl -s -m 30 \
  -H "Authorization: token ${GH_TOKEN}" \
  -H "Accept: application/vnd.github+json" \
  "https://api.github.com/repos/${REPO}/actions/workflows/${WORKFLOW}/runs?created=%3E${SINCE}&per_page=20")

# 统计成功/失败/最近一次时间
STATS=$(echo "${RUNS_JSON}" | python3 -c '
import json, sys
raw = sys.stdin.read()
try:
    d = json.loads(raw)
except Exception:
    print("ERR|0|0|0|读不到运行记录|返回内容无法解析"); sys.exit()
# GitHub 权限问题会返回 message 而不是 workflow_runs
if "workflow_runs" not in d:
    msg = str(d.get("message", "未知错误"))[:40]
    print(f"ERR|0|0|0|{msg}|API 被拒"); sys.exit()
runs = d["workflow_runs"]
ok  = sum(1 for r in runs if r.get("conclusion") == "success")
bad = sum(1 for r in runs if r.get("conclusion") in ("failure", "timed_out", "cancelled"))
total = len(runs)
last = runs[0]["created_at"][:16].replace("T", " ") + " UTC" if runs else "无记录"
print(f"OK|{total}|{ok}|{bad}|{last}|")
' 2>/dev/null)

IFS='|' read -r TAG TOTAL OK BAD LAST _ <<< "${STATS}"
log "运行 ${TOTAL} 次，成功 ${OK}，异常 ${BAD}，最近 ${LAST}"

# ---------- 2. 顺手确认 Supabase 当前是否活着 ----------
CODE=$(curl -s -m 25 -o /dev/null -w '%{http_code}' \
  -H "apikey: ${SB_KEY}" \
  "${SB_URL}/rest/v1/bobo_room?select=id&limit=1" 2>/dev/null)
log "Supabase 当前 HTTP ${CODE}"

# ---------- 3. 组消息 ----------
if [ "${TAG}" = "ERR" ]; then
  REASON="${DETAIL:-未知原因}"
  VERDICT="⚠️ 差点没查成"
  DETAIL="读取 GitHub 运行记录失败（${REASON}）。这不代表数据有问题，但这次报告不可靠，需要检查 token。"
elif [ "${TOTAL}" = "0" ]; then
  VERDICT="⚠️ 半个月一次都没跑"
  DETAIL="定时任务可能被 GitHub 停掉了（仓库长期没动静会这样）。需要去 Actions 里重新启用。"
elif [ "${BAD}" != "0" ]; then
  VERDICT="⚠️ 有 ${BAD} 次没跑成"
  DETAIL="15 天内共 ${TOTAL} 次检查，成功 ${OK} 次、异常 ${BAD} 次。建议去 Actions 看一眼日志。"
elif [ "${CODE}" != "200" ]; then
  VERDICT="⚠️ 保活正常，但数据这会儿不通"
  DETAIL="检查都跑了，但刚才访问 Supabase 返回 HTTP ${CODE}。可能是暂时的，也可能是刚休眠。"
else
  VERDICT="✅ 一切正常"
  DETAIL="15 天内检查 ${TOTAL} 次全部成功，数据这会儿能正常读写。"
fi

MSG="啵啵私厨 · 半月报
${VERDICT}

${DETAIL}

最近一次检查：${LAST}
数据状态：HTTP ${CODE}（200 = 正常）"

log "准备发送…"
echo "${MSG}"

# ---------- 4. 发飞书 ----------
if [ -z "${FEISHU_APP_ID:-}" ] || [ -z "${FEISHU_APP_SECRET:-}" ] || [ -z "${FEISHU_OPEN_ID:-}" ]; then
  log "缺飞书凭据，只打印不发送"
  exit 0
fi

TOKEN=$(curl -s -m 20 -X POST \
  "https://open.feishu.cn/open-apis/auth/v3/tenant_access_token/internal" \
  -H "Content-Type: application/json" \
  -d "{\"app_id\":\"${FEISHU_APP_ID}\",\"app_secret\":\"${FEISHU_APP_SECRET}\"}" \
  | python3 -c 'import json,sys; print(json.load(sys.stdin).get("tenant_access_token",""))')

if [ -z "${TOKEN}" ]; then
  log "取飞书 token 失败"
  exit 1
fi

# 组消息（用 python 生成 JSON，避免手拼转义出错）
BODY=$(python3 - "$FEISHU_OPEN_ID" "$MSG" <<'PY'
import json, sys
oid, msg = sys.argv[1], sys.argv[2]
print(json.dumps({
    "receive_id": oid,
    "msg_type": "text",
    "content": json.dumps({"text": msg}, ensure_ascii=False),
}, ensure_ascii=False))
PY
)

# 用 curl 发（本机 python 的 SSL 走系统证书链，会被拦截）
SEND_RAW=$(curl -s -m 25 -X POST \
  "https://open.feishu.cn/open-apis/im/v1/messages?receive_id_type=open_id" \
  -H "Authorization: Bearer ${TOKEN}" \
  -H "Content-Type: application/json; charset=utf-8" \
  -d "${BODY}")

RCODE=$(echo "${SEND_RAW}" | python3 -c 'import json,sys
try: print(json.load(sys.stdin).get("code","ERR"))
except Exception: print("ERR")' 2>/dev/null)

log "发送结果：code=${RCODE}"
if [ "${RCODE}" = "0" ]; then
  log "已送达"
else
  log "发送失败：${SEND_RAW:0:200}"
  exit 1
fi

# 有异常时让任务标红，方便你在 Actions 列表一眼看到
if [ "${VERDICT#⚠️}" != "${VERDICT}" ]; then
  exit 1
fi
exit 0