# LinkTracker

Telegram-бот, который отслеживает изменения по ссылкам (GitHub и StackOverflow) и присылает уведомления об обновлениях.

## Возможности

Команды бота:

| Команда | Что делает |
|---|---|
| `/start` | регистрация пользователя |
| `/help` | список команд |
| `/track` | начать отслеживать ссылку |
| `/untrack` | перестать отслеживать ссылку |
| `/list` | список отслеживаемых ссылок |
| `/cancel` | отмена текущего диалога |

## Архитектура

Система состоит из двух сервисов:

- **bot** принимает команды из Telegram и отправляет пользователю уведомления.
- **scrapper** хранит подписки, по расписанию проверяет ссылки и сообщает боту об изменениях.

```mermaid
flowchart LR
    TG[Telegram] <--> Bot[bot]
    Bot -->|gRPC| Scrapper[scrapper]
    Scrapper -->|gRPC или Kafka| Bot
    Scrapper --> Ext["GitHub, StackOverflow"]
    Scrapper --> PG[(PostgreSQL)]
    Scrapper --> VK[(Valkey)]
```

- Запросы бота к scrapper идут по gRPC, уведомления scrapper отправляет боту по gRPC или через Kafka (переключается параметром `NOTIFICATION_TYPE`).
- Подписки хранятся в PostgreSQL, схема создаётся миграциями Liquibase.
- Valkey (с Sentinel для отказоустойчивости) используется как кэш.

Спецификации API: [openapi.yaml бота](./bot/src/main/resources/openapi.yaml) и [openapi.yaml scrapper](./scrapper/src/main/resources/openapi.yaml), gRPC-контракты в [bot/src/main/proto](./bot/src/main/proto) и [scrapper/src/main/proto](./scrapper/src/main/proto).

## Стек

Java 25, Spring Boot 4.0.2, Maven (multi-module), gRPC, Kafka, PostgreSQL 16, Valkey, Liquibase, Resilience4j, Testcontainers.

## Модули

| Модуль | Назначение |
|---|---|
| `bot` | Telegram-бот |
| `scrapper` | подписки и проверка ссылок |
| `migrations` | миграции БД (Liquibase) |
| `build-report-aggregate` | агрегированные отчёты сборки |
| `ai-agent` | не подключён к проекту и в работе системы не участвует |

## Быстрый старт

Нужны JDK 25 (подойдёт Maven Wrapper из репозитория) и Docker.

1. Создайте файл `.env` из шаблона и заполните токены (`APP_TELEGRAM_TOKEN`, `GITHUB_TOKEN`, `STACKOVERFLOW_KEY`, `STACKOVERFLOW_ACCESS_KEY`):
   ```bash
   cp .env.example .env
   ```
2. Запустите всё через Docker Compose:
   ```bash
   docker compose up --build
   ```

## Запуск в Kubernetes (minikube)

Нужны `minikube`, `kubectl` и Docker. Из корня проекта, в Linux или WSL:

```bash
bash k8s/deploy.sh               # кластер, сборка образов и деплой
bash k8s/deploy.sh --no-build    # только деплой
bash k8s/deploy.sh --build-only  # только сборка образов
```

Скрипт сам создаёт кластер из 4 нод, выставляет лейблы и taints, собирает образы и применяет манифесты. Описание кластера: [docs/deploy-report.md](./docs/deploy-report.md). Проверка отказоустойчивости Valkey: `bash k8s/test-failover.sh`.

## Разработка

```bash
./mvnw verify    # сборка и тесты (нужен Docker для Testcontainers)
./mvnw compile -am spotless:check modernizer:modernizer spotbugs:check pmd:check pmd:cpd-check    # линтеры, как в CI
```

CI (GitLab) выполняет три стадии: сборка, линтеры, тесты.

## Документация

Отчёты:

- [HELP.md](./docs/HELP.md) — справка для разработки
- [Отчёт о соответствии 12 факторам](./docs/12-factor-app-report.md)
- [Отчёт о развёртывании в Kubernetes](./docs/deploy-report.md)
- [Отчёт об отказоустойчивости Valkey](./docs/valkey-report.md)

Спецификации и конфигурация:

- [OpenAPI бота](./bot/src/main/resources/openapi.yaml) и [OpenAPI scrapper](./scrapper/src/main/resources/openapi.yaml)
- gRPC-контракты: [bot](./bot/src/main/proto), [scrapper](./scrapper/src/main/proto)
- [Миграции БД](./migrations)
- [Манифесты Kubernetes](./k8s) и [скрипт деплоя](./k8s/deploy.sh)
- [docker-compose.yml](./docker-compose.yml) и [.env.example](./.env.example)
