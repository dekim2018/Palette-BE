-- 정산 수집 측정: 태그 하나의 결과를 센다. gen_events.py가 만든 이벤트만 고른다(태그 규칙은 그 파일 주석).
-- 사용: docker exec -i palette-postgres psql -U palette -d palette -v tag=3001 < load-test/settlement-collector/measure.sql
\set lo :tag::bigint * 1000000
\set hi :tag::bigint * 1000000 + 999999

\echo '== 이번 태그 =='
select :'tag' as tag;

\echo '== 정산 후보 수 / 같은 주문 항목 후보가 2개 이상인 항목 수(중복) =='
select count(*) as candidates,
       count(*) - count(distinct order_item_id) as duplicated_rows
from settlement.settlement_candidate
where order_id between :lo and :hi;

\echo '== 처리 기록 (consumer별 행 수) =='
select consumer, count(*) as rows
from settlement.processed_event
where event_id::text like lpad(:'tag', 8, '0') || '-%'
group by consumer
order by consumer;

\echo '== 후보 생성 이력 (처리 이력 테이블: 성공·거절) =='
select h.stage, h.result, count(*) as rows
from settlement.settlement_process_history h
join settlement.settlement_candidate c on c.id = h.target_id and h.target_type = 'CANDIDATE'
where c.order_id between :lo and :hi
group by h.stage, h.result;

\echo '== 처리 시간 (처리 기록 기준: 첫 처리 ~ 마지막 처리) =='
select count(*) as processed,
       min(processed_at) as first_at,
       max(processed_at) as last_at,
       round(extract(epoch from max(processed_at) - min(processed_at))::numeric, 3) as seconds,
       round(count(*) / nullif(extract(epoch from max(processed_at) - min(processed_at)), 0)::numeric, 1) as per_second
from settlement.processed_event
where consumer = 'settlement.order-confirmed' and event_id::text like lpad(:'tag', 8, '0') || '-%';
