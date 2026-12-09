// settlement-collector-service: 정산 수집. 구매 확정 이벤트(Kafka order.events) → 정산 후보(settlement_candidate).
// 정산 서비스(settlement-service)에서 수집 단계만 떼어 낸 서비스다. 같은 settlement 스키마를 쓰고,
// 엔티티와 후보 생성 로직, 마이그레이션은 settlement-core에서 가져온다. 마이그레이션은 settlement-service만 실행한다.
// k3s에서 돈다(infra/k8s/settlement-collector). Java 21·Lombok·Boot BOM·테스트 설정은 루트 allprojects에서 온다.
plugins {
	id("org.springframework.boot")
}

dependencies {
	// webmvc, data-jpa, validation, security, kafka, jjwt, springdoc은 common이 api로 준다
	implementation(project(":common"))
	implementation(project(":settlement-core"))

	developmentOnly("org.springframework.boot:spring-boot-devtools")
	runtimeOnly("org.postgresql:postgresql")

	testImplementation(testFixtures(project(":common")))   // OutboxTestEvent
	// 테스트는 빈 DB에서도 돌도록 settlement-core의 마이그레이션을 실행한다(운영에서는 끔, settlement-service가 실행)
	testImplementation("org.springframework.boot:spring-boot-starter-flyway")
	testRuntimeOnly("org.flywaydb:flyway-database-postgresql")
	testImplementation("org.springframework.boot:spring-boot-starter-data-jpa-test")
	testImplementation("org.springframework.boot:spring-boot-starter-webmvc-test")
	testImplementation("org.springframework.boot:spring-boot-starter-kafka-test")
}
