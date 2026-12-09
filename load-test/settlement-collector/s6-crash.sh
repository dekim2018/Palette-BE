#!/usr/bin/env bash
# 측정 6: 강제 종료(kill -9) 뒤 중복 없음
#  s4는 수집 서비스를 정상 종료(SIGTERM)로 내렸다. 정상 종료는 처리 중인 메시지를 끝내고 오프셋을 커밋한 뒤 내려가므로
#  "처리했는데 오프셋은 커밋 못 한" 메시지가 생기지 않는다. 여기서는 처리 도중 kill -9로 죽여 그런 메시지를 만든다.
#  1) 수집 서비스 1개를 띄우고 이벤트 COUNT건을 보낸다
#  2) 처리 수가 COUNT × k/(KILLS+1)에 닿으면 kill -9. 죽은 직후 DB 처리 수와 커밋된 오프셋을 기록한다
#     DB 처리 수 - 커밋된 오프셋 = DB에는 처리됐는데 오프셋은 커밋되지 않은 메시지(다시 켜면 다시 받는 메시지)
#     죽는 순간 처리 중이던 트랜잭션은 커밋되지 않아 DB에 남지 않는다(다시 받으면 처음부터 처리)
#  3) 다시 켜서 이어 처리한다. KILLS번 반복한 뒤 끝까지 처리하고 후보·처리 기록·처리 이력·중복을 센다
#  REWIND=N을 주면 죽인 뒤 커밋된 오프셋을 파티션마다 N씩 되돌린다. kill -9가 "DB 커밋 뒤, 오프셋 커밋 전"이라는
#  아주 짧은 틈에 맞을 때와 같은 상태(처리는 됐는데 오프셋은 커밋 안 됨)를 확실히 만들어, 다시 받은 메시지를 처리 기록이 거르는지 본다.
#  오프셋은 그룹에 멤버가 없을 때만 옮길 수 있어, 죽은 컨슈머의 세션이 끝날 때(기본 45초)까지 기다린 뒤 옮긴다
# 준비: 정산 서비스가 한 번 떠서 마이그레이션을 마친 상태(측정 중에는 없어도 됨), create-topic.sh
# 사용: load-test/settlement-collector/s6-crash.sh [태그 6001] [건수 5000] [죽이는 횟수 3]
source "$(dirname "$0")/lib.sh"

TAG=${1:-6001}
COUNT=${2:-5000}
KILLS=${3:-3}
REWIND=${REWIND:-0}
OUT="$RESULT_DIR/s6-crash-$TAG.txt"
: > "$OUT"

# order.events 파티션별 값의 합: 커밋된 오프셋(4번째 열) / 로그 끝 오프셋(5번째 열)
committed_sum() { kafka_bin kafka-consumer-groups.sh --describe --group "$COLLECTOR_GROUP" 2>/dev/null | awk -v t="$TOPIC" '$2==t && $4 ~ /^[0-9]+$/ {s+=$4} END {print s+0}'; }
log_end_sum() { kafka_bin kafka-get-offsets.sh --topic "$TOPIC" | awk -F: '{s+=$3} END {print s+0}'; }

stop_all_collectors
start_collector 1
wait_collector_ready 1
for _ in $(seq 1 60); do [ "$(group_members "$COLLECTOR_GROUP")" = "1" ] && break; sleep 1; done
wait_lag_zero "$COLLECTOR_GROUP" 300   # 이전 실행의 남은 메시지를 먼저 비운다
base=$(log_end_sum)                     # 이번 태그 메시지는 이 오프셋 뒤에 쌓인다
echo "보내기 전 로그 끝 오프셋 합: $base, 죽인 뒤 되돌릴 오프셋: 파티션마다 $REWIND" | tee -a "$OUT"
bash "$TOOL_DIR/send-events.sh" "$TAG" "$COUNT" 1 | tee -a "$OUT"

printf '%s\n' "회차,목표,죽인 시각,DB 처리 수,커밋된 오프셋(이번 태그),다시 받을 메시지,다시 켠 뒤 처리 재개까지(ms)" | tee -a "$OUT"
redeliver_total=0
for k in $(seq 1 "$KILLS"); do
  target=$(( COUNT * k / (KILLS + 1) ))
  while [ "$(processed_count "$TAG")" -lt "$target" ]; do sleep 0.2; done
  pid=$(cat "$RESULT_DIR/collector-1.pid")
  kill -9 "$pid"
  killed_at=$(date '+%H:%M:%S')
  rm -f "$RESULT_DIR/collector-1.pid"
  sleep 2
  processed=$(processed_count "$TAG")
  committed=$(( $(committed_sum) - base ))
  if [ "$REWIND" -gt 0 ]; then
    for _ in $(seq 1 120); do [ "$(group_members "$COLLECTOR_GROUP")" = "0" ] && break; sleep 1; done
    kafka_bin kafka-consumer-groups.sh --group "$COLLECTOR_GROUP" --topic "$TOPIC" --reset-offsets --shift-by "-$REWIND" --execute > /dev/null
    committed=$(( $(committed_sum) - base ))
  fi
  redeliver=$(( processed - committed ))
  redeliver_total=$(( redeliver_total + redeliver ))
  mv "$RESULT_DIR/collector-1.log" "$RESULT_DIR/collector-1.crash$k.log"

  t0=$(now_ms)
  start_collector 1
  wait_collector_ready 1
  # 처리 재개: 처리 수가 죽었을 때보다 늘어난 시각(새 메시지를 처리하기 시작함)
  while [ "$(processed_count "$TAG")" -le "$processed" ]; do sleep 0.2; done
  t1=$(now_ms)
  echo "$k,$target,$killed_at,$processed,$committed,$redeliver,$((t1 - t0))" | tee -a "$OUT"
done

wait_processed "$TAG" "$COUNT" 900 > /dev/null
wait_lag_zero "$COLLECTOR_GROUP" 300
sleep 2
logs=("$RESULT_DIR"/collector-1.crash*.log "$RESULT_DIR/collector-1.log")
lo=$((TAG * 1000000)); hi=$((TAG * 1000000 + 999999))
{
  echo "--- 끝까지 처리한 뒤"
  docker exec -i "$PG_CONTAINER" psql -U palette -d palette -v tag="$TAG" < "$TOOL_DIR/measure.sql"
  echo "다시 받은 메시지(죽을 때마다 DB 처리 수 - 커밋된 오프셋의 합): $redeliver_total"
  echo "커밋된 오프셋(이번 태그): $(( $(committed_sum) - base )) / 보낸 수 $COUNT"
  echo "수집 서비스 로그(죽기 전후 전체) - 후보 생성: $(cat "${logs[@]}" | grep -c "정산 후보 생성 orderId=$TAG" || true)건"
  echo "수집 서비스 로그 - 후보가 이미 있어 건너뜀(2차 방어선): $(cat "${logs[@]}" | grep -c '정산 후보가 이미 있어 건너뜀' || true)건"
  echo "수집 서비스 로그 - ERROR: $(cat "${logs[@]}" | grep -c ' ERROR ' || true)건"
  echo "처리 이력 중 이번 태그 후보에 대한 행: $(psql_q -c "select count(*) from settlement.settlement_process_history h join settlement.settlement_candidate c on c.id = h.target_id and h.target_type = 'CANDIDATE' where c.order_id between $lo and $hi")"
  echo "DLT 토픽: $(kafka_bin kafka-topics.sh --list | grep -c "^$TOPIC-dlt$" || true)개"
} | tee -a "$OUT"
stop_all_collectors
log "결과: $OUT"
