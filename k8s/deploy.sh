#!/usr/bin/env bash
# делает скрипт по принципу fail-fast (любая ошибка в пайплайне завершает его немедленно и отмечает неуспешным целиком)
set -euo pipefail

on_exit() {
  code=$?
  if [ "$code" -ne 0 ]; then
    echo "ОШИБКА: скрипт завершился с кодом $code."
  fi
  read -r -p "Нажмите Enter, чтобы закрыть окно"
}
trap on_exit EXIT

cd "$(dirname "$0")/.."
NS=link-tracker
ENV_FILE=".env"

# ноды в кластере
CP_NODE=minikube
DATA_NODE=minikube-m02
APP_NODE=minikube-m03
CACHE_NODE=minikube-m04
NODES=("$CP_NODE" "$DATA_NODE" "$APP_NODE" "$CACHE_NODE")

# размер кластера и ресурсы нод
CLUSTER_NODES=${#NODES[@]}
NODE_CPUS=2
NODE_MEMORY=2500mb

# флаги для запуска скрипта
DO_BUILD=1
DO_DEPLOY=1

usage() {
  echo "Использование: $0 [--no-build | --build-only]"
  echo "  без параметров  сборка образов + деплой"
  echo "  --no-build        только деплой, образы не пересобираются"
  echo "  --build-only      только сборка образов на app-ноде, без деплоя"
}

for arg in "$@"; do
  case "$arg" in
    --no-build)   DO_BUILD=0 ;;
    --build-only) DO_DEPLOY=0 ;;
    -h|--help)    usage; exit 0 ;;
    *)            echo "неизвестный параметр: $arg"; usage; exit 1 ;;
  esac
done

if [ "$DO_BUILD" -eq 0 ] && [ "$DO_DEPLOY" -eq 0 ]; then
  echo "--no-build и --build-only несовместимы"
  usage
  exit 1
fi

# функция извлечения пар ключ=значение из .env
env_get() { grep -E "^$1=" "$ENV_FILE" | head -n 1 | cut -d= -f2- | tr -d '\r'; }

require_node() {
  kubectl get node "$1" >/dev/null 2>&1 || { echo "нода $1 не найдена в кластере (minikube node list)"; exit 1; }
}

# создать ноды в миникубе
ensure_cluster() {
  if ! minikube status >/dev/null 2>&1; then
    if docker ps -a --format '{{.Names}}' | grep -qx "$CP_NODE"; then
      echo "==> запуск существующего кластера minikube"
      minikube start
    else
      echo "==> создание кластера minikube ($CLUSTER_NODES нод)"
      minikube start --nodes "$CLUSTER_NODES" --cpus "$NODE_CPUS" --memory "$NODE_MEMORY"
    fi
  fi

  # добавить к существующему кластеру недостающие ноды
  current=$(kubectl get nodes --no-headers | wc -l)
  while [ "$current" -lt "$CLUSTER_NODES" ]; do
    echo "==> добавление ноды ($((current + 1)) из $CLUSTER_NODES)"
    minikube node add
    current=$((current + 1))
  done
}

ensure_cluster

if [ "$DO_BUILD" -eq 1 ]; then
  require_node "$APP_NODE"

  echo "==> сборка образов на ноде $APP_NODE"
  minikube image build -n "$APP_NODE" -t link-tracker/scrapper:0.0.1   -f scrapper/Dockerfile .
  minikube image build -n "$APP_NODE" -t link-tracker/bot:0.0.1        -f bot/Dockerfile .
  minikube image build -n "$APP_NODE" -t link-tracker/migrations:0.0.1 -f migrations/Dockerfile .
fi

if [ "$DO_DEPLOY" -eq 0 ]; then
  echo "==> образы собраны, деплой пропущен (--build-only)"
  exit 0
fi

[ -f "$ENV_FILE" ] || { echo "нет $ENV_FILE"; exit 1; }

echo "==> ноды: лейблы и taints"
for n in "${NODES[@]}"; do
  require_node "$n"
done
kubectl taint node "$CP_NODE" node-role.kubernetes.io/control-plane:NoSchedule --overwrite
kubectl label node "$DATA_NODE"  role=data  --overwrite
kubectl taint node "$DATA_NODE"  role=data:NoSchedule  --overwrite
kubectl label node "$APP_NODE"   role=app   --overwrite
kubectl taint node "$APP_NODE"   role=app:NoSchedule   --overwrite
kubectl label node "$CACHE_NODE" role=cache --overwrite
kubectl taint node "$CACHE_NODE" role=cache:NoSchedule --overwrite

# проверяет существующие деплои (тег образа тот же, поэтому после пересборки их надо перезапустить)
existing=$(kubectl -n "$NS" get deploy scrapper bot -o name 2>/dev/null || true)

echo "==> namespace, config, secret"
kubectl apply -f k8s/00-namespace.yml -f k8s/01-common-config.yml
kubectl -n "$NS" create secret generic link-tracker-secrets \
  --from-literal=APP_TELEGRAM_TOKEN="$(env_get APP_TELEGRAM_TOKEN)" \
  --from-literal=GITHUB_TOKEN="$(env_get GITHUB_TOKEN)" \
  --from-literal=STACKOVERFLOW_KEY="$(env_get STACKOVERFLOW_KEY)" \
  --from-literal=STACKOVERFLOW_ACCESS_KEY="$(env_get STACKOVERFLOW_ACCESS_KEY)" \
  --from-literal=POSTGRES_DB="$(env_get POSTGRES_DB)" \
  --from-literal=POSTGRES_USER="$(env_get POSTGRES_USER)" \
  --from-literal=POSTGRES_PASSWORD="$(env_get POSTGRES_PASSWORD)" \
  --dry-run=client -o yaml | kubectl apply -f -

echo "==> postgres, kafka, valkey + sentinel"
kubectl apply -f k8s/10-postgres.yml -f k8s/20-kafka.yml -f k8s/30-valkey.yml
for s in postgres kafka valkey valkey-sentinel; do
  kubectl -n "$NS" rollout status "sts/$s" --timeout=300s
done

echo "==> миграции"
kubectl -n "$NS" delete job migrations --ignore-not-found
kubectl apply -f k8s/40-migrations-job.yml
kubectl -n "$NS" wait --for=condition=complete job/migrations --timeout=300s

echo "==> scrapper, bot"
kubectl apply -f k8s/50-scrapper.yml -f k8s/60-bot.yml
# Рестарт только если образы пересобраны
if [ "$DO_BUILD" -eq 1 ] && [ -n "$existing" ]; then
  kubectl -n "$NS" rollout restart deploy/scrapper deploy/bot
fi
kubectl -n "$NS" rollout status deploy/scrapper --timeout=300s
kubectl -n "$NS" rollout status deploy/bot --timeout=300s

echo "==> кластер успешно запущен"
kubectl -n "$NS" get pods -o wide
