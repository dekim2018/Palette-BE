-- 정산 수집 측정: 태그 하나가 만든 행을 지운다(처리 이력 → 후보 → 처리 기록). 로컬 전용.
-- gen_events.py의 번호 규칙(주문 ID = 태그 × 1,000,000 + 순번, eventId 앞 8자리 = 태그)으로 고르므로
-- 같은 범위의 다른 데이터가 있으면 함께 지워진다.
-- 사용: docker exec -i palette-postgres psql -U palette -d palette -v tag=3001 < load-test/settlement-collector/cleanup.sql
\set lo :tag::bigint * 1000000
\set hi :tag::bigint * 1000000 + 999999

begin;
delete from settlement.settlement_process_history h
using settlement.settlement_candidate c
where h.target_type = 'CANDIDATE' and h.target_id = c.id and c.order_id between :lo and :hi;
delete from settlement.settlement_candidate where order_id between :lo and :hi;
delete from settlement.processed_event where event_id::text like lpad(:'tag', 8, '0') || '-%';
commit;
