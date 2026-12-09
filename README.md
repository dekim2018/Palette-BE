# 팔레트 (Palette)

> 다양한 셀러의 뷰티·의류 상품으로 나만의 취향을 완성하는 입점형 이커머스 플랫폼

팔레트는 여러 판매자가 입점해 상품을 팔고, 플랫폼이 중개·결제·정산을 맡는 백엔드 서비스입니다. 모든 주문은 토스페이먼츠로 충전한 **예치금**으로 결제하고, 결제 금액은 구매 확정 전까지 플랫폼이 보관(홀딩)했다가 매월 10일 수수료 10%를 뺀 금액을 판매자에게 정산합니다.

- 문서: [기획서](docs/palette_proposal.md) · [정책](docs/palette_policy.md) · [예외 처리](docs/palette_exception_handling.md) · ERD(`docs/palette.erd`)

## 주요 기능

| 기능 | 내용 |
| --- | --- |
| 회원/인증 | 이메일 인증 가입(가입 시 예치금 지갑 생성), JWT 로그인, 회원 탈퇴 |
| 판매자 | 입점 신청 → 관리자 승인(판매자 상태 APPROVED), 철회 요청, 관리자 제재 |
| 상품 | 상품 등록·수정·삭제, 판매 중지 요청·심사, 2단계 카테고리(뷰티/의류), 재고 조정·이력 |
| 검색 | 상품명·카테고리 검색, 최신/가격순 정렬, 품절 제외 |
| 장바구니·주문 | 여러 판매자 상품을 한 주문으로, 주문 생성 시 재고 예약(15분 미결제 시 만료), 결제 전 취소, 반품(1회), 결제 후 7일 자동 구매 확정 |
| 예치금·결제 | 토스페이먼츠 충전(1만 원 단위), 지갑 → 홀딩 결제, 미사용 충전 건 취소, 반품 환불 |
| 월 정산 | 구매 확정 이벤트로 정산 후보 수집(정산 수집 서비스), 매월 1~9일 사전 판별, 10일 Spring Batch 확정, 지급 예정일에 지급 스케줄러가 지급, 결과 모름 재확인과 원장 재대조 |
| 관리자 | 판매자 심사·제재, 판매 중지, 반품 승인, 실패 거래 조회, 정산 관리 |

## 기술 스택

| 구분 | 기술 |
| --- | --- |
| Language | Java 21 |
| Framework | Spring Boot 4.1.1 (Web MVC, Data JPA, Validation, Batch) |
| Database | PostgreSQL 17 |
| Build | Gradle 9.7.1 (Kotlin DSL) |
| API 문서 | springdoc-openapi 3.1.1 (Swagger UI) |
| Messaging | Kafka (Outbox 이벤트) |
| Search | Elasticsearch |
| Infra | Docker Compose(앱 7개), k3s(ai, settlement-collector), Nginx, Grafana·Loki·Prometheus·Tempo |
| 기타 | Spring Security + JWT, Redis, 토스페이먼츠·헥토, Lombok |
| 협업 | GitHub, Jira(이슈 자동 연동) |

## 아키텍처

입점형 이커머스. 예치금 결제, 구매 확정 전 홀딩, 월 정산을 서비스별로 나눈 MSA입니다.

```
nginx → gateway(JWT 검사) → 서비스 → (HTTP / Kafka) → 다른 서비스
```

| 서비스 | 포트 | 실행 | 맡는 일 |
| --- | --- | --- | --- |
| gateway | 8000 | Compose | 인증, 라우팅 |
| member-service | 8081 | Compose | 회원, 판매자, 인플루언서 |
| market-service | 8082 | Compose | 상품, 검색, 장바구니, 주문, 쿠폰, 협약 |
| payment-service | 8083 | Compose | 예치금, 충전, 결제, 환불, 홀딩, 정산 지급 |
| settlement-service | 8084 | Compose | 월 정산 확정(Spring Batch), 지급, 결과 모름 재확인, 원장 재대조 |
| settlement-collector-service | 8088 | k3s | 정산 수집: 구매 확정 이벤트 → 정산 후보 |
| delivery-service | 8085 | Compose | 배송, 택배 추적 |
| notification-service | 8086 | Compose | 알림(SSE) |
| ai-service | 8087 | k3s | AI 추천, FAQ 챗봇 |

- 데이터 서버: PostgreSQL(서비스별 스키마), Kafka(Outbox 이벤트), Redis, Elasticsearch
- 정산 두 서비스는 같은 `settlement` 스키마를 쓰고, 공통 코드(엔티티, 정책, 마이그레이션)는 라이브러리 모듈 `settlement-core`에 있습니다. 스키마의 주인은 `settlement-service`입니다.

### 핵심 설계 결정

| 영역 | 결정 | 근거 |
| --- | --- | --- |
| 결제 | 선점 → 트랜잭션 밖 PG 호출 → 결과 기록, 결과를 모르면 PROCESSING으로 두고 재확인 | #327, #447 |
| 정산 | 수집(이벤트) → 사전 판별 → 월 확정 Job → 지급 스케줄러, 지급은 멱등 키 3구간과 출력 대사 | #359, #361, #395 |
| 정산 수집 분리 | 수집을 별도 서비스로 떼어 스케줄러가 없는 수집만 파티션 수까지 늘릴 수 있게 함 | 공유 계약 6장 |
| 이벤트 | outbox → Kafka, 받는 쪽은 처리 기록으로 중복 방지 | #396, #412 |
| 검색 | Elasticsearch, 변경은 outbox 이벤트로 색인 | #350, #412 |

## 프로젝트 구조

```
beadv8_2_TRSS_BE
├── settings.gradle.kts             # 모듈 등록
├── build.gradle.kts                # 모든 모듈 공통 설정(allprojects) + 루트 모놀리스
├── src                             # 기존 모놀리스(Application.java, db/migration). 서비스로 옮기고 남은 부분으로, `./gradlew :bootRun`(8080)으로 실행
├── common                          # 모든 서비스가 같이 쓰는 global·shared·standard (라이브러리)
├── gateway
├── member-service
├── market-service
├── payment-service
├── settlement-core                 # 정산 두 서비스가 같이 쓰는 엔티티, 정책, 리포지토리, 마이그레이션 (라이브러리)
├── settlement-service
├── settlement-collector-service
├── delivery-service
├── notification-service
├── ai-service
├── load-test                       # 측정 도구
├── docs                            # 기획서, 정책, 공유 계약, 예외 처리, 정산 지급 기준
└── infra                           # Compose, k3s(k8s/), Nginx, 모니터링, 배포 스크립트
```

각 서비스는 `boundedContext/<컨텍스트>` 아래 `in / app / domain / out` 헥사고날(포트-어댑터) 레이어를 가집니다. 서비스끼리는 `common`의 `shared` 이벤트와 DTO, 내부 HTTP API로만 연결합니다.

- 문서: [공유 계약](docs/palette_shared_contract.md) · [예외 처리](docs/palette_exception_handling.md) · [정산 지급 기준](docs/palette_settlement_payout_criteria.md) · [정책](docs/palette_policy.md) · [기획서](docs/palette_proposal.md)

## 실행 방법

### 사전 준비

- JDK 21
- Docker, Docker Compose

### 1. 저장소 받기

```bash
git clone https://github.com/prgrms-be-adv-devcourse/beadv8_2_TRSS_BE.git
cd beadv8_2_TRSS_BE
```

### 2. 데이터베이스 실행

```bash
docker compose -f infra/compose.yaml up -d
```

Compose 파일을 `infra/`로 옮기기 전에 띄운 컨테이너가 남아 있으면 이름이 겹쳐 실행이 실패합니다. 처음 한 번만 `docker rm -f palette-postgres palette-redis palette-kafka`로 지우고 다시 실행합니다.

PostgreSQL 17 컨테이너(`palette-postgres`)가 `localhost:5432`에 뜹니다. 기본 계정은 DB `palette` / 사용자 `palette` / 비밀번호 `palette`입니다.

함께 Redis(`localhost:6379`)와 Kafka(`palette-kafka`, `localhost:9092`)도 뜹니다. Kafka는 Outbox 릴레이가 이벤트를 발행하는 곳입니다(개발 가이드 6.5).

DB 테이블은 앱이 시작될 때 Flyway가 `src/main/resources/db/migration`의 마이그레이션으로 만듭니다.

DB가 처음 만들어질 때 `infra/postgres/init/01-init-schemas.sh`가 서비스별 스키마와 계정(`member`/`member_user`, `market`, `payment`, `settlement`, `notification`, `ai`)과 모든 스키마를 읽기만 하는 `readonly_user`도 만듭니다. 로컬 비밀번호는 계정 이름과 같습니다(예: `member_user` / `member_user`). 지금 앱은 아직 `palette` 계정과 `public` 스키마를 씁니다. 기존 DB에 이 스키마들이 없다면 아래 "로컬 DB 초기화"로 다시 만들면 생깁니다.

### 3. 환경 변수 파일 만들기

```bash
cp .env.example .env
```

`.env`에 `JWT_SECRET`, `ACCOUNT_ENCRYPTION_PASSWORD`, `ACCOUNT_ENCRYPTION_SALT`를 채웁니다. 값이 없으면 앱과 테스트가 시작되지 않습니다. `.env`는 Git에 올리지 않습니다.

### 4. 애플리케이션 실행

IntelliJ에서는 공유된 실행 구성 `Application (local)`을 실행합니다(Active profiles: `local`). 실행 구성을 직접 만들 때도 Active profiles에 `local`을 넣습니다. 터미널에서는 실행할 때마다 아래처럼 실행합니다.

```bash
SPRING_PROFILES_ACTIVE=local ./gradlew :bootRun
```

`local` 프로필은 SQL 로그 같은 로컬 전용 설정(`application-local.yaml`)을 켭니다.

서비스 모듈은 모듈 이름으로 실행합니다. 정산을 로컬에서 끝까지 보려면 정산 서비스를 먼저 띄워 마이그레이션을 적용한 뒤 수집 서비스를 띄웁니다.

```bash
SPRING_PROFILES_ACTIVE=local ./gradlew :settlement-service:bootRun            # 8084, 마이그레이션 실행
SPRING_PROFILES_ACTIVE=local ./gradlew :settlement-collector-service:bootRun  # 8088, 구매 확정 이벤트 수집
```

### 5. 확인

- API 서버: http://localhost:8080
- Swagger UI: http://localhost:8080/swagger-ui/index.html

### 테스트

```bash
./gradlew test
```

테스트도 로컬 Docker DB와 `.env`를 사용합니다.

### 로컬 DB 초기화

기존 DB에 Flyway 이력이 없거나 스키마가 맞지 않아 앱이 뜨지 않으면, DB 볼륨을 지우고 다시 만듭니다. **로컬 DB의 모든 데이터가 삭제됩니다.**

```bash
docker compose -f infra/compose.yaml down -v
docker compose -f infra/compose.yaml up -d
```

### 환경 변수

`.env` 또는 시스템 환경변수로 넣습니다. 전체 항목은 `.env.example`을 참고합니다. DB는 기본값으로 로컬 Docker DB에 접속하고, 다른 DB를 쓰려면 아래 값을 바꿉니다.

| 변수 | 기본값 | 설명 |
| --- | --- | --- |
| `DB_HOST` | `localhost` | DB 호스트 |
| `DB_PORT` | `5432` | DB 포트 |
| `DB_NAME` | `palette` | DB 이름 |
| `DB_USERNAME` | `palette` | DB 사용자 |
| `DB_PASSWORD` | `palette` | DB 비밀번호 |

## API 규칙

- Base URL: `/api/v1`
- 인증: `Authorization: Bearer <Access Token>`. 판매자 API는 `/seller/**`, 관리자 API는 `/admin/**`
- 응답: 성공·실패 모두 `RsData { resultCode, msg, data }`. HTTP 상태는 `resultCode` 앞자리와 같습니다. 성공은 생성 포함 모두 200(`200-1`)입니다

```json
{ "resultCode": "200-1", "msg": "주문이 생성되었습니다.", "data": { "orderId": 123 } }
{ "resultCode": "402-INSUFFICIENT_BALANCE", "msg": "예치금 잔액이 부족합니다.", "data": { "shortage": 18000 } }
```

전체 API 목록은 [기획서 3장](docs/palette_proposal.md), 오류 코드는 [예외 처리 가이드](docs/palette_exception_handling.md)를 참고하세요.



## 협업 규칙

- 브랜치: `main`(배포) ← `develop`(통합) ← `{type}/TRSS-{이슈번호}-{설명}`
  - 예: `feature/TRSS-8-signup-email-auth`, `chore/TRSS-9-docs`
- 이슈: GitHub 이슈를 만들면 Jira에 자동으로 등록됩니다(`.github/workflows/jira-issue-sync.yml`)
- PR: `develop`으로 보내고, PR 템플릿의 체크리스트를 채웁니다
