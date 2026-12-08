#!/bin/bash
# Volta uma aplicação ao estado inicial antes de cada experimento:
# sem HPA/VPA, 1 réplica, recursos originais do manifesto e JVM recém-iniciada.
# Executar dentro da VM, na raiz do repositório.
#
# Uso: ./scripts/09-reset-app.sh <cpu-bound|io-bound|memory-bound>
#
# Convenção de nomes: o HPA de uma aplicação se chama <app>-hpa e o VPA <app>-vpa.
set -e

APP=$1
case "$APP" in
  cpu-bound)    PORTA=8081; URL="/v1/cpu_bound/primos?enesimo=1000" ;;
  io-bound)     PORTA=8082; URL="/v1/io_bound/arquivo" ;;
  memory-bound) PORTA=8083; URL="/v1/main/estatisticas?enesimo=1000" ;;
  *) echo "Uso: $0 <cpu-bound|io-bound|memory-bound>"; exit 1 ;;
esac

kubectl delete hpa "$APP-hpa" --ignore-not-found
kubectl delete vpa "$APP-vpa" --ignore-not-found

# Reaplica o manifesto (volta para 1 réplica e os recursos originais) e recria o
# pod, descartando ajustes do VPA e o heap acumulado pela JVM
kubectl apply -f "k8s/$APP.yaml"
kubectl rollout restart "deployment/$APP"
kubectl rollout status "deployment/$APP" --timeout=300s

# Espera os pods antigos terminarem, para sobrar só 1
while [ "$(kubectl get pods -l app="$APP" --no-headers | wc -l)" -gt 1 ]; do
  sleep 2
done

# Aquecimento: a primeira requisição é mais lenta (JIT da JVM; no io-bound
# ainda cria o arquivo de 100 MB). Não queremos isso dentro do experimento.
for i in 1 2 3; do
  curl -s -o /dev/null -w "aquecimento $i: HTTP %{http_code} em %{time_total}s\n" \
    --max-time 120 "localhost:$PORTA$URL"
done

kubectl get pods -l app="$APP"
