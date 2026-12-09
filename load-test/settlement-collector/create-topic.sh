#!/usr/bin/env bash
# order.events 토픽을 파티션 3개로 만든다(이미 있으면 파티션 수만 확인).
# 로컬 Kafka는 자동 생성이 꺼져 있다(KAFKA_AUTO_CREATE_TOPICS_ENABLE=false). 평소에는 market의 outbox 릴레이가
# topicPartitions(3)로 만들지만, market 없이 측정할 때는 이 스크립트로 먼저 만든다.
# 사용: load-test/settlement-collector/create-topic.sh [파티션 수, 기본 3]
source "$(dirname "$0")/lib.sh"

PARTITIONS=${1:-3}
kafka_bin kafka-topics.sh --create --if-not-exists --topic "$TOPIC" --partitions "$PARTITIONS" --replication-factor 1
kafka_bin kafka-topics.sh --describe --topic "$TOPIC"
actual=$(kafka_bin kafka-topics.sh --describe --topic "$TOPIC" | awk '/PartitionCount/ {for (i=1;i<=NF;i++) if ($i ~ /^PartitionCount/) print $(i+1)}')
if [ "$actual" != "$PARTITIONS" ]; then
  echo "주의: $TOPIC 파티션이 ${actual}개입니다(원하는 값 $PARTITIONS). 줄일 수는 없고, 늘리려면 kafka-topics.sh --alter --partitions" >&2
  exit 1
fi
