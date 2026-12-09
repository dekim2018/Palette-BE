#!/usr/bin/env python3
"""
구매 확정 이벤트(OrderConfirmedEvent) 생성기.

market의 outbox 릴레이(OutboxKafkaSender)가 order.events로 보내는 것과 같은 모양의 메시지를 만든다.
  - 키: orderId (같은 주문은 같은 파티션)
  - 헤더: eventType=OrderConfirmedEvent
  - 값: 봉투 JSON (EventMessages.toJson과 같은 필드: eventId, eventType, occurredAt, aggregateType, aggregateId, payload)

kafka-console-producer.sh의 parse.headers, parse.key 형식(헤더<TAB>키<TAB>값)으로 한 줄씩 표준 출력에 쓴다.

측정 실행을 서로 구분하려고 "태그"(정수)를 쓴다. 같은 태그로 만든 이벤트는 아래 규칙으로 SQL에서 골라낼 수 있다.
  - eventId      = '{tag:08d}-0000-4000-8000-{순번:012d}'   → processed_event.event_id::text like '{tag:08d}-%'
  - orderId      = tag * 1,000,000 + 순번                    → settlement_candidate.order_id between tag*1e6 and tag*1e6+999999
  - orderItemId  = orderId * 10 + 항목번호(1부터)

사용: python3 gen_events.py --tag 3001 --count 1000 [--items 1] [--start 0]
"""
import argparse
import json
import sys
from datetime import datetime, timedelta, timezone

KST = timezone(timedelta(hours=9))
SELLERS = 50          # 판매자 1~50에 고르게 나눈다
UNIT_PRICE = 10_000


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("--tag", type=int, required=True, help="측정 실행 태그(1~99999999)")
    p.add_argument("--count", type=int, required=True, help="만들 이벤트(주문) 수, 최대 999,999")
    p.add_argument("--items", type=int, default=1, help="주문 하나의 항목 수(1~9)")
    p.add_argument("--start", type=int, default=0, help="순번 시작값(같은 태그로 나눠 보낼 때)")
    a = p.parse_args()
    if not (1 <= a.tag <= 99_999_999) or not (1 <= a.items <= 9) or a.start + a.count > 999_999:
        sys.exit("태그는 1~99999999, items는 1~9, start+count는 999,999 이하여야 합니다")

    now = datetime.now(KST).replace(tzinfo=None)
    ts = now.isoformat(timespec="microseconds")
    out = sys.stdout
    for seq in range(a.start, a.start + a.count):
        order_id = a.tag * 1_000_000 + seq
        items = []
        for i in range(1, a.items + 1):
            qty = 1 + (seq + i) % 3
            items.append({
                "orderItemId": order_id * 10 + i,
                "productId": 1000 + (seq + i) % 200,
                "sellerId": 1 + (seq + i) % SELLERS,
                "unitPrice": UNIT_PRICE,
                "quantity": qty,
                "lineAmount": UNIT_PRICE * qty,
                "productCouponDiscount": 0,
                "productName": f"측정 상품 {(seq + i) % 200}",
                "optionName": None,
            })
        envelope = {
            "eventId": f"{a.tag:08d}-0000-4000-8000-{seq:012d}",
            "eventType": "OrderConfirmedEvent",
            "occurredAt": ts,
            "aggregateType": "ORDER",
            "aggregateId": order_id,
            "payload": {
                "orderId": order_id,
                "buyerId": 1,
                "confirmedAt": ts,
                "confirmType": "MANUAL",
                "items": items,
            },
        }
        out.write("eventType:OrderConfirmedEvent\t")
        out.write(str(order_id))
        out.write("\t")
        out.write(json.dumps(envelope, ensure_ascii=False, separators=(",", ":")))
        out.write("\n")


if __name__ == "__main__":
    main()
