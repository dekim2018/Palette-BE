#!/usr/bin/env bash
# 측정 3: 컨슈머 그룹 전환 시 중복 없음
#  1) 분리 전 코드(develop)의 정산 서비스가 구매 확정 이벤트를 처리한다(그룹 settlement, 처리 기록 이름 settlement.order-confirmed)
#  2) 옛 서비스를 내리고 새 정산 서비스(마이그레이션) → 수집 서비스(새 그룹 settlement-collector)를 띄운다
#  3) 새 그룹은 처음 구독이라 auto-offset-reset: earliest로 Kafka에 남은 이벤트를 처음부터 다시 읽는다
#  4) 후보·처리 기록·처리 이력이 늘지 않았는지, 수집 서비스가 "이미 처리한 이벤트"로 건너뛰었는지(2차 방어선까지 가지 않았는지) 본다
# 준비: create-topic.sh, 옛 정산 서비스 jar(OLD_SETTLEMENT_JAR). 토픽에 다른 이벤트가 없어야 결과를 읽기 쉽다(새로 만든 토픽에서 실행)
# 1)이 끝난 뒤 멈췄으면 FROM_STEP=2로 2)부터 이어 한다(결과 파일에 덧붙임)
# 사용: OLD_SETTLEMENT_JAR=<develop 빌드 jar> load-test/settlement-collector/s3-group-switch.sh [태그 3001] [주문 수 1000]
source "$(dirname "$0")/lib.sh"

TAG=${1:-3001}
COUNT=${2:-1000}
ITEMS=2
FROM_STEP=${FROM_STEP:-1}
OUT="$RESULT_DIR/s3-group-switch-$TAG.txt"

if [ "$(group_lag "$COLLECTOR_GROUP")" != "-1" ]; then
  echo "그룹 $COLLECTOR_GROUP 이 이미 있습니다. 처음 구독을 재현하려면 수집 서비스를 모두 끄고 그룹을 지운 뒤 실행하세요:" >&2
  echo "  docker exec $KAFKA_CONTAINER /opt/kafka/bin/kafka-consumer-groups.sh --bootstrap-server localhost:9092 --delete --group $COLLECTOR_GROUP" >&2
  exit 1
fi

stop_all_collectors; stop_proc settlement; stop_proc old-settlement

if [ "$FROM_STEP" = "1" ]; then
OLD_SETTLEMENT_JAR=${OLD_SETTLEMENT_JAR:?develop에서 빌드한 settlement-service jar 경로}
: > "$OUT"
log "1) 옛 정산 서비스(develop)로 처리" | tee -a "$OUT"
start_settlement "$OLD_SETTLEMENT_JAR" old-settlement
bash "$TOOL_DIR/send-events.sh" "$TAG" "$COUNT" "$ITEMS" | tee -a "$OUT"
wait_processed "$TAG" "$COUNT" 600 > /dev/null
wait_lag_zero settlement 120
{
  echo "--- 옛 서비스 처리 직후"
  docker exec -i "$PG_CONTAINER" psql -U palette -d palette -v tag="$TAG" < "$TOOL_DIR/measure.sql"
  echo "처리 이력 전체 행 수: $(psql_q -c 'select count(*) from settlement.settlement_process_history')"
} | tee -a "$OUT"
stop_proc old-settlement
fi

before_hist=$(psql_q -c 'select count(*) from settlement.settlement_process_history')
before_cand=$(psql_q -c 'select count(*) from settlement.settlement_candidate')
before_proc=$(psql_q -c 'select count(*) from settlement.processed_event')

log "2) 새 정산 서비스 → 수집 서비스(새 그룹)" | tee -a "$OUT"
start_settlement "$SETTLEMENT_JAR" settlement
start_collector 1
wait_collector_ready 1
sleep 5   # 파티션 배정
wait_lag_zero "$COLLECTOR_GROUP" 300
sleep 3   # 마지막 메시지 트랜잭션 커밋 여유
{
  echo "--- 수집 서비스가 같은 이벤트를 처음부터 다시 읽은 뒤"
  kafka_bin kafka-consumer-groups.sh --describe --group "$COLLECTOR_GROUP"
  docker exec -i "$PG_CONTAINER" psql -U palette -d palette -v tag="$TAG" < "$TOOL_DIR/measure.sql"
  after_hist=$(psql_q -c 'select count(*) from settlement.settlement_process_history')
  after_cand=$(psql_q -c 'select count(*) from settlement.settlement_candidate')
  after_proc=$(psql_q -c 'select count(*) from settlement.processed_event')
  read_total=$(kafka_bin kafka-consumer-groups.sh --describe --group "$COLLECTOR_GROUP" | awk -v t="$TOPIC" '$2==t {s+=$4} END {print s+0}')
  echo "수집 서비스가 다시 읽은 메시지(커밋된 오프셋 합): $read_total"
  echo "정산 후보 행: $before_cand → $after_cand (늘어난 수 $((after_cand - before_cand)))"
  echo "처리 기록 행: $before_proc → $after_proc (늘어난 수 $((after_proc - before_proc)))"
  echo "처리 이력 행: $before_hist → $after_hist (늘어난 수 $((after_hist - before_hist)))"
  echo "수집 서비스 로그 - 후보 생성: $(grep -c '정산 후보 생성 orderId' "$RESULT_DIR/collector-1.log" || true)건"
  echo "수집 서비스 로그 - 후보가 이미 있어 건너뜀(2차 방어선): $(grep -c '정산 후보가 이미 있어 건너뜀' "$RESULT_DIR/collector-1.log" || true)건"
  echo "수집 서비스 로그 - ERROR: $(grep -c ' ERROR ' "$RESULT_DIR/collector-1.log" || true)건"
  echo "DLT 토픽: $(kafka_bin kafka-topics.sh --list | grep -c "^$TOPIC-dlt$" || true)개 (0이면 DLT로 간 메시지 없음)"
} | tee -a "$OUT"
log "결과: $OUT"
