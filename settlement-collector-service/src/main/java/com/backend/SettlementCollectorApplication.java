package com.backend;

import java.util.TimeZone;

import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;

/**
 * 정산 수집 서비스. 구매 확정 이벤트(Kafka order.events)를 받아 정산 후보를 만든다.
 * 월 정산(확정), 지급, 관리자와 판매자 정산 API는 settlement-service가 맡는다. 두 서비스는 같은 settlement 스키마를 쓴다.
 */
@SpringBootApplication
public class SettlementCollectorApplication {

	public static final String TIME_ZONE = "Asia/Seoul";

	public static void main(String[] args) {
		// 정산월은 구매 확정일(KST)이 속한 달이므로 JVM 기본 시간대를 KST로 고정한다(settlement-service와 같음)
		TimeZone.setDefault(TimeZone.getTimeZone(TIME_ZONE));
		SpringApplication.run(SettlementCollectorApplication.class, args);
	}
}
