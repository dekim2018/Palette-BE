#!/usr/bin/env bash
# 측정 5: 수평 확장. 수집 인스턴스 1, 2, 3개(포트만 다르게)로 이벤트 COUNT건을 처리하는 속도
#  - 인스턴스를 먼저 띄우고 파티션 배정이 끝난 뒤(그룹 멤버 수 = 인스턴스 수) 이벤트를 보낸다(기동·리밸런싱 시간을 빼려고)
#  - 처리량 = 처리 수 ÷ (마지막 처리 시각 - 첫 처리 시각), processed_event.processed_at 기준
#  - 인스턴스 수마다 REPS번 반복. 태그 = 5000 + 인스턴스 수 × 10 + 회차
# 준비: 정산 서비스(스키마 주인)가 한 번 떠서 마이그레이션을 마친 상태. 측정 중에는 정산 서비스가 없어도 된다
# 중간에 멈췄으면 MIN=<이어 할 인스턴스 수>로 그 수부터 이어 한다(떠 있는 인스턴스는 그대로 쓰고, CSV에 덧붙임)
# 사용: load-test/settlement-collector/s5-scale.sh [건수 10000] [최대 인스턴스 3]
source "$(dirname "$0")/lib.sh"

COUNT=${1:-10000}
MAX=${2:-3}
REPS=${REPS:-3}
OUT="$RESULT_DIR/s5-scale.txt"
CSV="$RESULT_DIR/s5-scale.csv"
MIN=${MIN:-1}
if [ "$MIN" = "1" ]; then
  : > "$OUT"
  echo "instances,rep,tag,count,send_ms,first_at,last_at,seconds,per_second,wall_ms,per_instance" > "$CSV"
  stop_all_collectors
fi
for n in $(seq "$MIN" "$MAX"); do
  running "collector-$n" || start_collector "$n"
  for i in $(seq 1 "$n"); do wait_collector_ready "$i"; done
  # 파티션 배정 완료 대기
  for _ in $(seq 1 120); do
    [ "$(group_members "$COLLECTOR_GROUP")" = "$n" ] && break; sleep 1
  done
  sleep 5
  { echo "=== 인스턴스 ${n}개: 파티션 배정"; kafka_bin kafka-consumer-groups.sh --describe --group "$COLLECTOR_GROUP" --members --verbose; } | tee -a "$OUT"

  for rep in $(seq 1 "$REPS"); do
    tag=$((5000 + n * 10 + rep))
    before=()
    for i in $(seq 1 "$n"); do before+=("$(grep -c '정산 후보 생성 orderId' "$RESULT_DIR/collector-$i.log" || true)"); done
    t0=$(now_ms)
    send_ms=$( { bash "$TOOL_DIR/send-events.sh" "$tag" "$COUNT" 1 | sed -E 's/.* ([0-9]+)ms$/\1/'; } )
    t2=$(wait_processed "$tag" "$COUNT" 1200)
    sleep 1
    row=$(psql_q -F ',' -c "select min(processed_at), max(processed_at),
             round(extract(epoch from max(processed_at) - min(processed_at))::numeric, 3),
             round(count(*) / nullif(extract(epoch from max(processed_at) - min(processed_at)), 0)::numeric, 1)
           from settlement.processed_event where consumer = '$COLLECTOR_CONSUMER' and event_id::text like '$(printf '%08d' "$tag")-%'")
    share=""
    for i in $(seq 1 "$n"); do
      after=$(grep -c '정산 후보 생성 orderId' "$RESULT_DIR/collector-$i.log" || true)
      share="$share${share:+/}$((after - before[i-1]))"
    done
    echo "$n,$rep,$tag,$COUNT,$send_ms,$row,$((t2 - t0)),$share" | tee -a "$CSV"
    sleep 3
  done
done

{
  echo "=== 요약 (인스턴스 수별 처리량 중앙값, 건/초)"
  for n in $(seq 1 "$MAX"); do
    awk -F, -v n="$n" 'NR>1 && $1==n {print $9}' "$CSV" | sort -n | awk -v n="$n" '{a[NR]=$1} END {printf "인스턴스 %d개: %s (회차별: ", n, a[int((NR+1)/2)]; for (i=1;i<=NR;i++) printf "%s%s", a[i], (i<NR?", ":")\n")}'
  done
} | tee -a "$OUT"
log "결과: $OUT, $CSV"
