package com.backend.boundedContext.settlement.collector.in;

import com.backend.boundedContext.settlement.app.SettlementCreateCandidatesUseCase;
import com.backend.global.eventConsumer.ProcessedEvents;
import com.backend.global.outbox.EventMessages;
import com.backend.shared.event.DomainEvent;
import com.backend.shared.event.EventEnvelope;
import com.backend.shared.order.event.OrderConfirmedEvent;
import lombok.RequiredArgsConstructor;
import org.apache.kafka.clients.consumer.ConsumerRecord;
import org.apache.kafka.common.header.Header;
import org.springframework.kafka.annotation.KafkaListener;
import org.springframework.stereotype.Component;
import org.springframework.transaction.annotation.Transactional;

import java.nio.charset.StandardCharsets;

/**
 * 정산 수집 서비스(settlement-collector-service)의 컨슈머. 주문의 구매 확정 이벤트를 Kafka(order.events)로 받아 정산 후보를 만든다.
 *
 * 정산 서비스에서 수집 단계만 떼어 낸 것이다. 월 정산(확정), 지급, 관리자 API는 settlement-service에 남고,
 * 두 서비스는 같은 settlement 스키마를 쓴다(엔티티와 후보 생성 로직은 settlement-core). 이 서비스는 스케줄러가 없어
 * 파드를 여러 개 띄워도 되고, 그때는 order.events 파티션(3개)이 파드에 나눠진다.
 *
 * 흐름: 주문 확정 → outbox 저장 → 릴레이가 Kafka 발행 → 이 컨슈머(groupId = settlement-collector)
 * 한 메시지를 하나의 트랜잭션에서 처리한다(@Transactional).
 *   1. order.events에 함께 오는 다른 주문 이벤트는 무시한다. eventType 헤더로 먼저 거르고(payload를 읽지 않음),
 *      헤더가 없는 메시지(콘솔로 다시 보낸 DLT 메시지 등)는 봉투의 eventType만 읽어 거른다.
 *      그래서 이 앱이 아직 모르는 새 이벤트 타입이 헤더 없이 와도 역직렬화 실패로 DLT에 쌓이지 않는다
 *   2. 같은 트랜잭션 안에서 eventId를 processed_event에 기록한다. 이미 있으면(재전달) 아무것도 하지 않는다
 *   3. 정산 후보를 만든다
 * 3이 실패하면 2의 기록도 함께 롤백되므로, 같은 메시지를 다시 받으면 처음부터 다시 처리한다.
 * 실패한 메시지는 1·2·4·8초 간격으로 다시 받고(총 5번), 그래도 실패하면 order.events-dlt로 간다(KafkaConsumerConfig).
 * order_item_id 유니크로 후보 중복을 한 번 더 막는다(이중 안전망).
 */
@Component
@RequiredArgsConstructor
public class SettlementOrderConfirmedListener {

    /**
     * Kafka groupId. 정산 서비스(groupId settlement, 판매자 이벤트)와 따로 둔다. 두 서비스가 한 그룹을 쓰면 한쪽이 재시작할 때마다
     * 다른 쪽 컨슈머까지 파티션을 다시 나눠 받는다.
     * 새 그룹이라 처음 구독할 때 auto-offset-reset: earliest로 Kafka에 남은(보관 72시간) 이벤트를 처음부터 읽는다.
     * 이미 정산 서비스가 처리한 이벤트는 아래 CONSUMER 이름이 같아 processed_event에서 건너뛰고, order_item_id 유니크가 한 번 더 막는다
     */
    static final String GROUP_ID = "settlement-collector";

    /**
     * processed_event.consumer 값. 리스너 단위로 정한다(서비스.리스너).
     * 서비스 이름 하나로 두면 같은 서비스의 다른 리스너가 같은 이벤트를 따로 받을 때 먼저 처리한 쪽의 기록 때문에 건너뛴다
     * 예전 이름("settlement")으로 남은 기록은 옮기지 않는다. 이미 처리한 메시지는 오프셋이 커밋돼 다시 오지 않고,
     * DLT를 다시 보내 같은 이벤트가 와도 order_item_id 유니크와 후보 생성의 중복 건너뛰기가 막는다.
     * 수집을 settlement-service에서 이 서비스로 옮기면서도 이 값을 바꾸지 않는다. 바꾸면 정산 서비스가 처리한 이벤트를 다시 처리하려 든다
     */
    static final String CONSUMER = "settlement.order-confirmed";

    /** OutboxKafkaSender가 붙이는 이벤트 타입 헤더 */
    private static final String EVENT_TYPE_HEADER = "eventType";

    private final SettlementCreateCandidatesUseCase settlementCreateCandidatesUseCase;
    private final EventMessages eventMessages;
    private final ProcessedEvents processedEvents;

    @KafkaListener(topics = "order.events", groupId = GROUP_ID)
    @Transactional
    public void handle(ConsumerRecord<String, String> record) {
        // 다루지 않는 이벤트는 payload를 읽기 전에 거른다. 이 앱이 모르는 새 이벤트 타입이어도 DLT로 보내지 않는다
        Header eventType = record.headers().lastHeader(EVENT_TYPE_HEADER);
        String type = eventType != null
                ? new String(eventType.value(), StandardCharsets.UTF_8)
                : eventMessages.eventTypeOf(record.value());   // 헤더가 없으면 봉투의 eventType만 읽는다
        if (!OrderConfirmedEvent.class.getSimpleName().equals(type)) return;

        EventEnvelope<DomainEvent> envelope = eventMessages.read(record.value());
        if (!(envelope.payload() instanceof OrderConfirmedEvent event)) return;           // 타입 이름과 payload가 다르면 무시
        if (!processedEvents.markProcessed(envelope.eventId(), CONSUMER)) return;       // 이미 처리한 이벤트
        settlementCreateCandidatesUseCase.createCandidates(event.orderId(), event.confirmedAt(), event.items(), envelope.eventId());
    }
}