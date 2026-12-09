#!/usr/bin/env bash
# 측정 4: 장애 격리. 수집 서비스를 끈 채 관리자 정산 API가 정상인지, 다시 켜면 밀린 이벤트를 얼마 만에 따라잡는지
#  1) 수집 서비스를 모두 끈다
#  2) 관리자 API(미리보기, 요약, 실행 결과, 후보 목록)를 각 REPEAT번 부른다
#  3) 구매 확정 이벤트 COUNT건을 보낸다 → lag가 COUNT로 쌓인다. 밀린 상태에서 2)를 다시 한다
#  4) 수집 서비스 1개를 다시 켜고, 켠 시각 / 기동 완료 / 마지막 처리 시각을 잰다
# 미리보기는 상호명·제재 여부를 회원 서비스(8081)에서 읽는다. 8081이 비어 있으면 가짜 회원 서버(fake_member.py)를 띄운다
# 관리자 인증: 로컬은 gateway 헤더(X-Member-Id, X-Member-Role)를 그대로 믿는다(JwtTokenFilter)
# 사용: load-test/settlement-collector/s4-isolation.sh [태그 4001] [건수 5000]
source "$(dirname "$0")/lib.sh"

TAG=${1:-4001}
COUNT=${2:-5000}
REPEAT=${REPEAT:-20}
MONTH=$(date '+%Y-%m')
BASE=http://localhost:8084
OUT="$RESULT_DIR/s4-isolation-$TAG.txt"
: > "$OUT"

api_check() {   # 제목
  echo "--- 관리자 API: $1 (각 ${REPEAT}번)"
  local path
  for path in "/api/v1/admin/settlements/preview?month=$MONTH" "/api/v1/admin/settlements/summary?month=$MONTH" \
              "/api/v1/admin/settlements/runs" "/api/v1/admin/settlement-candidates?month=$MONTH"; do
    local ok=0 codes="" times=()
    for _ in $(seq 1 "$REPEAT"); do
      local r; r=$(curl -s -o /dev/null -w '%{http_code} %{time_total}' -H 'X-Member-Id: 1' -H 'X-Member-Role: ADMIN' "$BASE$path")
      local code=${r%% *}
      [ "$code" = "200" ] && ok=$((ok+1)) || codes="$codes $code"
      times+=("${r##* }")
    done
    local p50; p50=$(printf '%s\n' "${times[@]}" | sort -n | awk '{a[NR]=$1} END {printf "%.0f", a[int((NR+1)/2)]*1000}')
    printf '  %-55s 200 응답 %d/%d, 중앙값 %sms%s\n' "${path%%\?*}" "$ok" "$REPEAT" "$p50" "${codes:+, 실패 코드:$codes}"
  done
}

running settlement || start_settlement
if ! lsof -nP -iTCP:8081 -sTCP:LISTEN > /dev/null 2>&1; then
  python3 "$TOOL_DIR/fake_member.py" 8081 > "$RESULT_DIR/fake-member.log" 2>&1 & echo $! > "$RESULT_DIR/fake-member.pid"
  sleep 1
  log "가짜 회원 서버 시작 (8081)" | tee -a "$OUT"
fi

log "0) 비교 기준: 수집 서비스 켜짐" | tee -a "$OUT"
running collector-1 || { start_collector 1; wait_collector_ready 1; sleep 5; }
api_check "수집 서비스 켜짐" | tee -a "$OUT"

log "1) 수집 서비스 끔" | tee -a "$OUT"
stop_all_collectors
echo "수집 그룹 멤버 수: $(group_members "$COLLECTOR_GROUP")" | tee -a "$OUT"
api_check "수집 서비스 꺼짐" | tee -a "$OUT"

log "2) 수집 서비스가 꺼진 동안 이벤트 ${COUNT}건" | tee -a "$OUT"
bash "$TOOL_DIR/send-events.sh" "$TAG" "$COUNT" 1 | tee -a "$OUT"
sleep 2
echo "밀린 메시지(lag): $(group_lag "$COLLECTOR_GROUP")" | tee -a "$OUT"
api_check "이벤트가 밀린 상태" | tee -a "$OUT"
echo "처리된 수(아직 0이어야 함): $(processed_count "$TAG")" | tee -a "$OUT"

log "3) 수집 서비스 다시 켬" | tee -a "$OUT"
t0=$(now_ms)
start_collector 1
wait_collector_ready 1
t1=$(now_ms)
t2=$(wait_processed "$TAG" "$COUNT" 900)
sleep 2
{
  echo "켠 시각 → 기동 완료: $(( (t1 - t0) )) ms"
  echo "켠 시각 → 밀린 ${COUNT}건 처리 완료(processed_event 기준, 0.5초 간격 확인): $(( (t2 - t0) )) ms"
  echo "기동 완료 → 처리 완료: $(( (t2 - t1) )) ms"
  echo "밀린 메시지(lag): $(group_lag "$COLLECTOR_GROUP")"
  docker exec -i "$PG_CONTAINER" psql -U palette -d palette -v tag="$TAG" < "$TOOL_DIR/measure.sql"
} | tee -a "$OUT"
stop_proc fake-member
log "결과: $OUT"
