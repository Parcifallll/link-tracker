# Описание кластера link-tracker

Кластер minikube из 4 нод (2 CPU и 2500 МБ на ноду, кластер создается скриптом `deploy.sh`).
Поды распределяются по нодам в соответствии с их taints, tolerations, nodeSelector и affinity/antiAffinity.
Scrapper, Bot, Postgres, Kafka запущены в одном экземпляре, Valkey и Sentinel по 3 реплики.

## Ноды

| Нода                     | Лейбл        | Ограничения (taints)                               | Привязанные поды (nodeSelector)                              | Допуски (tolerations)                       |
|--------------------------|--------------|----------------------------------------------------|--------------------------------------------------------------|---------------------------------------------|
| minikube (control-plane) | нет          | `node-role.kubernetes.io/control-plane:NoSchedule` | нет                                                          | наши поды не допускаются                    |
| minikube-m02ё            | `role=data`  | `role=data:NoSchedule`                             | postgres, kafka                                              | postgres, kafka, valkey, sentinel           |
| minikube-m03             | `role=app`   | `role=app:NoSchedule`                              | scrapper, bot, migrations                                    | scrapper, bot, migrations, valkey, sentinel |
| minikube-m04             | `role=cache` | `role=cache:NoSchedule`                            | нет (valkey и sentinel предпочитают ноду через nodeAffinity) | valkey, sentinel                            |

Лейблы и taints выставляет `deploy.sh`. Taint запрещает запуск чужих подов на ноде, лейбл нужен, чтобы `nodeSelector` мог её выбрать (по роли ноды).

У каждого пода в манифесте заданы `nodeSelector` для выбора роли и `tolerations` для допуска на ноду с taint.

## Манифесты

### 00-namespace
Namespace `link-tracker`, в нём живут все ресурсы.

### 01-common-config: ConfigMap
Конфиг с общими параметрами для сервисов.

### 10-postgres: StatefulSet
**PVC**: основная БД

**nodeSelector**: role: data

**tolerations**: { key: role, operator: Equal, value: data, effect: NoSchedule }

### 20-kafka: StatefulSet
PVC: Брокер сообщений с координатором

**nodeSelector**: role: data

**tolerations**: { key: role, operator: Equal, value: data, effect: NoSchedule }

### 30-valkey: StatefulSet
Распределенные valkey и valkey-sentinel, два StatefulSet по 3 реплики. Скрипты запуска лежат в ConfigMap `valkey-scripts`. Данные не сохраняются между перезапусками (`emptyDir`, `save ""`, `appendonly no`).

Мастером при первом старте становится `valkey-0`, остальные его реплицируют; дальше мастера выбирает Sentinel (подробно в [valkey-report.md](./valkey-report.md)).

**tolerations**: допуск на ноды `data`, `app` и `cache`

**podAntiAffinity** (required): для отказоустойчивости две реплики одного типа не могут оказаться на одной ноде, на каждой ноде не больше одного Valkey и одного Sentinel

**nodeAffinity** (preferred): `role=cache`, по возможности на m04, иначе на любую допустимую ноду
**podManagementPolicy** (OrderedReady): поды создаются по очереди, `valkey-0` первым занимает предпочтительную ноду
Services: `valkey-headless` и `valkey-sentinel` (headless, нужны для адресов вида `valkey-0.valkey-headless...`).

### 40-migrations-job: Job
Миграции БД (Liquibase), Применяет `db.changelog-master.xml` к Postgres. `deploy.sh` пересоздаёт его при каждом деплое.

**nodeSelector**: role: app

**tolerations**: { key: role, operator: Equal, value: app, effect: NoSchedule }

### 50-scrapper: Deployment
Сервис опроса ссылок, подключается к Postgres, к bot по gRPC (`bot:9091`) и к Valkey через Sentinel.

**nodeSelector**: role: app

**tolerations**: { key: role, operator: Equal, value: app, effect: NoSchedule }
**пробы**: startup, readiness и liveness через `/actuator/health`

### 60-bot: Deployment
Telegram-бот, обращается к scrapper по gRPC, токен Telegram берёт из секрета.

**nodeSelector**: role: app

**tolerations**: { key: role, operator: Equal, value: app, effect: NoSchedule }

**пробы**: startup, readiness и liveness через `/actuator/health`

## Образы

* Собственные образы (`scrapper`, `bot`, `migrations`) собираются командой `minikube image build -n minikube-m03` на app-ноде, `imagePullPolicy: Never`
* Публичные образы (Postgres, Kafka, Valkey, busybox) каждая нода скачивает сама при первом запуске пода благодаря `imagePullPolicy: IfNotPresent`
* Образы пересобираются при каждом деплое, но если репозиторий менялся (кроме файлов из `.dockerignore`), то сборка быстрая из из кэша. Если образы пересобраны, а деплойменты уже есть, `deploy.sh` перезапускает `scrapper` и `bot`.

## Результат деплоя:
![img.png](../img/img.png)
