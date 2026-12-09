#!/usr/bin/env bash
# 구매 확정 이벤트를 order.events로 보낸다. 형식은 gen_events.py 참고.
# 사용: load-test/settlement-collector/send-events.sh <태그> <건수> [주문당 항목 수, 기본 1]
# 보낸 건수와 걸린 시간(ms)을 출력한다.
source "$(dirname "$0")/lib.sh"

TAG=${1:?태그}
COUNT=${2:?건수}
ITEMS=${3:-1}

start=$(now_ms)
python3 "$TOOL_DIR/gen_events.py" --tag "$TAG" --count "$COUNT" --items "$ITEMS" \
  | docker exec -i "$KAFKA_CONTAINER" /opt/kafka/bin/kafka-console-producer.sh \
      --bootstrap-server localhost:9092 --topic "$TOPIC" \
      --property parse.key=true --property parse.headers=true \
      --producer-property acks=all --producer-property linger.ms=5 > /dev/null
end=$(now_ms)
log "보냄: 태그 $TAG, ${COUNT}건(항목 ${ITEMS}개씩), $((end - start))ms"
