#!/usr/bin/env bash
# 측정 2: 끝까지 동작. 구매 확정 이벤트 1건(항목 2개) → 수집 서비스 → 정산 후보 2개
# 준비: 정산 서비스와 수집 서비스 1이 떠 있어야 한다(s3 다음에 실행하면 그대로 쓴다)
# 사용: load-test/settlement-collector/s2-end-to-end.sh [태그 2001]
source "$(dirname "$0")/lib.sh"

TAG=${1:-2001}
OUT="$RESULT_DIR/s2-end-to-end-$TAG.txt"
: > "$OUT"
running collector-1 || { start_collector 1; wait_collector_ready 1; sleep 5; }

bash "$TOOL_DIR/send-events.sh" "$TAG" 1 2 | tee -a "$OUT"
wait_processed "$TAG" 1 60 > /dev/null
sleep 1
lo=$((TAG * 1000000))
{
  echo "--- 수집 서비스 로그(이 주문)"
  grep -h "orderId=$lo " "$RESULT_DIR"/collector-*.log | awk '{t=$1; sub(/^.* : /, ""); print t, $0}'
  echo "--- 정산 후보"
  psql_q -F ' | ' -c "select id, order_id, order_item_id, seller_id, sale_price, fee, payout_amount, status, settlement_month, source_event_id
                       from settlement.settlement_candidate where order_id = $lo order by order_item_id"
  echo "--- 처리 기록"
  psql_q -F ' | ' -c "select event_id, consumer, processed_at from settlement.processed_event where event_id::text like '$(printf '%08d' "$TAG")-%'"
} | tee -a "$OUT"
log "결과: $OUT"
