// settlement-core: 정산 서비스(settlement-service)와 정산 수집 서비스(settlement-collector-service)가 함께 쓰는 라이브러리.
// 두 서비스가 같은 settlement 스키마를 쓰므로 엔티티, 상태 규칙, 정책(SettlementPolicy), 리포지토리, 정산 후보 생성,
// Flyway 마이그레이션(db/migration)을 한곳에 둔다. 실행 jar가 아니라 라이브러리 jar로 만든다(bootJar 없음).
// 스키마의 주인은 settlement-service다. 마이그레이션은 settlement-service만 실행하고, 수집 서비스는 실행하지 않는다.
// Java 21·Lombok·Boot BOM·테스트 설정은 루트 allprojects에서 온다.
plugins {
	`java-library`
}

dependencies {
	// webmvc, data-jpa, validation, security, kafka, jjwt, springdoc은 common이 api로 준다.
	// 엔티티와 리포지토리가 common의 BaseIdAndTime, DomainException, shared DTO를 그대로 드러내므로 api로 노출한다
	api(project(":common"))
}
