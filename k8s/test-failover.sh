#!/usr/bin/env bash
# скрипт демонстрирует отказоустойчивость Valkey (master failover)
set -euo pipefail

NS=link-tracker
# приостанавливаем только valkey-master, сентинелы всегда живые
SENTINEL=valkey-sentinel-1

master() {
  kubectl -n "$NS" exec "$SENTINEL" -- valkey-cli -p 26379 sentinel get-master-addr-by-name mymaster | head -n 1
}

old=$(master)
node=$(kubectl -n "$NS" get pod "${old%%.*}" -o jsonpath='{.spec.nodeName}')

freeze()   { minikube ssh -n "$node" -- "sudo pkill -STOP -f '[v]alkey-server'"; }
unfreeze() { minikube ssh -n "$node" -- "sudo pkill -CONT -f '[v]alkey-server'"; }

echo "мастер до:    $old (нода $node)"
trap unfreeze EXIT
echo "==> пауза мастера на 10с"
freeze
sleep 10
unfreeze
trap - EXIT
echo "==> мастер возвращён"
sleep 5
echo "мастер после: $(master)"
