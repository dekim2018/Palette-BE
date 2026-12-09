#!/usr/bin/env bash
# 정산 수집 서비스 측정 스크립트의 공통 함수. 다른 스크립트가 source 한다. 레포 루트에서 실행한다(.env를 읽기 위해).
# 로컬 전용: 서비스를 내렸다 올리고, 컨슈머 그룹 오프셋을 옮긴다. 개발 서버·운영에서 실행하지 않는다.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TOOL_DIR="$ROOT/load-test/settlement-collector"
RESULT_DIR="${RESULT_DIR:-$ROOT/load-test/results/settlement-collector}"
PG_CONTAINER="${PG_CONTAINER:-palette-postgres}"
KAFKA_CONTAINER="${KAFKA_CONTAINER:-palette-kafka}"
TOPIC="order.events"
COLLECTOR_GROUP="settlement-collector"
COLLECTOR_CONSUMER="settlement.order-confirmed"   # processed_event.consumer (정산 서비스 시절과 같은 이름)

SETTLEMENT_JAR="${SETTLEMENT_JAR:-$ROOT/settlement-service/build/libs/settlement-service-0.0.1-SNAPSHOT.jar}"
COLLECTOR_JAR="${COLLECTOR_JAR:-$ROOT/settlement-collector-service/build/libs/settlement-collector-service-0.0.1-SNAPSHOT.jar}"
JAVA_OPTS="${JAVA_OPTS:--Xms256m -Xmx512m}"

mkdir -p "$RESULT_DIR"

log() { printf '[%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }
now_ms() { python3 -c 'import time; print(int(time.time()*1000))'; }

kafka_bin() { local cmd=$1; shift; docker exec -i "$KAFKA_CONTAINER" "/opt/kafka/bin/$cmd" --bootstrap-server localhost:9092 "$@"; }
psql_q() { docker exec -i "$PG_CONTAINER" psql -U palette -d palette -v ON_ERROR_STOP=1 -qtAX "$@"; }

# 이 태그로 보낸 이벤트 중 processed_event에 기록된 수
processed_count() { psql_q -c "select count(*) from settlement.processed_event where consumer = '$COLLECTOR_CONSUMER' and event_id::text like '$(printf '%08d' "$1")-%'"; }

# 컨슈머 그룹의 남은 메시지 수(파티션 lag 합). 그룹이 없으면 -1
group_lag() {
  local out
  out=$(kafka_bin kafka-consumer-groups.sh --describe --group "$1" 2>/dev/null | awk -v t="$TOPIC" '$2==t {s+=$6; n++} END {if (n) print s; else print -1}')
  echo "${out:--1}"
}

# 그룹에 붙어 있는 컨슈머(인스턴스) 수
group_members() { kafka_bin kafka-consumer-groups.sh --describe --group "$1" --members 2>/dev/null | awk -v g="$1" '$1==g && $2 ~ /^consumer-/ {n++} END {print n+0}'; }

wait_log() {   # 파일 패턴 제한초
  local file=$1 pattern=$2 limit=${3:-180} i=0
  until grep -q "$pattern" "$file" 2>/dev/null; do
    if grep -q "APPLICATION FAILED TO START" "$file" 2>/dev/null; then log "기동 실패: $file"; grep -A6 "^Description:" "$file"; return 1; fi
    sleep 1; i=$((i+1))
    if [ "$i" -ge "$limit" ]; then log "시간 초과: $file 에서 '$pattern' 을 못 찾음"; tail -30 "$file"; return 1; fi
  done
}

# 정산 서비스(스키마 주인, Flyway). 회원·결제가 없으니 스케줄러는 끈다(월 정산·지급·원장 재대조·outbox 릴레이)
start_settlement() {   # jar 이름(로그용)
  local jar=${1:-$SETTLEMENT_JAR} name=${2:-settlement} logf="$RESULT_DIR/${2:-settlement}.log"
  log "정산 서비스 시작 ($name, 8084)"
  # &가 java 한 명령에만 걸리게 cd를 따로 둔다(그래야 $!가 java PID다)
  ( cd "$ROOT" || exit 1; SETTLEMENT_PORT=8084 SETTLEMENT_SCHEDULING_ENABLED=false \
      SETTLEMENT_DB_USERNAME=settlement_user SETTLEMENT_DB_PASSWORD=settlement_user \
      nohup java $JAVA_OPTS -jar "$jar" > "$logf" 2>&1 & echo $! > "$RESULT_DIR/$name.pid" )
  wait_log "$logf" "Started .* in " 240
  log "정산 서비스 준비됨 ($name)"
}

# 수집 서비스 인스턴스. 번호마다 포트만 다르다(1 → 8088, 2 → 8089, ...). 포트가 겹치면 COLLECTOR_BASE_PORT로 시작값을 바꾼다
start_collector() {   # 번호
  local idx=$1 port=$(( ${COLLECTOR_BASE_PORT:-8088} + $1 - 1 )) logf="$RESULT_DIR/collector-$1.log"
  log "수집 서비스 $idx 시작 ($port)"
  ( cd "$ROOT" || exit 1; SETTLEMENT_COLLECTOR_PORT=$port \
      SETTLEMENT_DB_USERNAME=settlement_user SETTLEMENT_DB_PASSWORD=settlement_user \
      nohup java $JAVA_OPTS -jar "$COLLECTOR_JAR" > "$logf" 2>&1 & echo $! > "$RESULT_DIR/collector-$idx.pid" )
}

wait_collector_ready() { wait_log "$RESULT_DIR/collector-$1.log" "Started .* in " 240; }

stop_proc() {   # pid 파일 이름(확장자 없이)
  local f="$RESULT_DIR/$1.pid"
  [ -f "$f" ] || return 0
  local pid; pid=$(cat "$f")
  if kill -0 "$pid" 2>/dev/null; then
    kill "$pid"
    for _ in $(seq 1 60); do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
    kill -0 "$pid" 2>/dev/null && kill -9 "$pid"
  fi
  rm -f "$f"
  log "$1 종료 (pid $pid)"
}

# pid 파일의 프로세스가 살아 있는지(기동에 실패해 남은 pid 파일은 거짓)
running() { [ -f "$RESULT_DIR/$1.pid" ] && kill -0 "$(cat "$RESULT_DIR/$1.pid")" 2>/dev/null; }

stop_all_collectors() { for f in "$RESULT_DIR"/collector-*.pid; do [ -e "$f" ] && stop_proc "$(basename "$f" .pid)"; done; return 0; }

# processed_event 수가 기대값에 닿을 때까지 기다린다. 닿은 시각(ms)을 출력한다
wait_processed() {   # 태그 기대값 제한초
  local tag=$1 expected=$2 limit=${3:-600} start; start=$(date +%s)
  while :; do
    local c; c=$(processed_count "$tag")
    if [ "$c" -ge "$expected" ]; then now_ms; return 0; fi
    if [ $(( $(date +%s) - start )) -ge "$limit" ]; then log "시간 초과: 태그 $tag 처리 $c/$expected" >&2; return 1; fi
    sleep 0.5
  done
}

# 그룹 lag가 0이 될 때까지 기다린다
wait_lag_zero() {   # 그룹 제한초
  local group=$1 limit=${2:-600} start; start=$(date +%s)
  while :; do
    local lag; lag=$(group_lag "$group")
    [ "$lag" = "0" ] && return 0
    if [ $(( $(date +%s) - start )) -ge "$limit" ]; then log "시간 초과: $group lag=$lag" >&2; return 1; fi
    sleep 1
  done
}
