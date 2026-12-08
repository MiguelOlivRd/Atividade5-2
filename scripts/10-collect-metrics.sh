#!/bin/bash
# Coleta as métricas do cluster durante um experimento, até ser interrompido (Ctrl+C).
# Executar dentro da VM, iniciando antes do teste de carga e parando depois que
# a aplicação voltar ao repouso (para registrar também a redução de réplicas).
#
# Uso: ./scripts/10-collect-metrics.sh <app> <nome_do_experimento> [intervalo_s]
#   ex.: ./scripts/10-collect-metrics.sh cpu-bound cpu_hpa_agressiva 15
#
# Gera em ~/resultados/<nome_do_experimento>/:
#   pods.csv   uma linha por pod a cada coleta: uso de CPU/memória, requests e
#              limits efetivos (mudam com o VPA), se está pronto e reinícios
#   escala.csv uma linha por coleta: réplicas, estado do HPA e recomendação do VPA
# O timestamp é em segundos Unix, como o *_stats_history.csv do Locust.
# Sem 'set -e' de propósito: uma falha momentânea do kubectl não deve parar a coleta.

APP=$1
NOME=$2
INTERVALO=${3:-15}
if [ -z "$APP" ] || [ -z "$NOME" ]; then
  echo "Uso: $0 <app> <nome_do_experimento> [intervalo_s]"
  exit 1
fi

DIR=~/resultados/$NOME
mkdir -p "$DIR"
PODS=$DIR/pods.csv
ESCALA=$DIR/escala.csv

echo "timestamp,pod,cpu_m,mem_mi,req_cpu,req_mem,lim_cpu,lim_mem,pronto,reinicios" > "$PODS"
echo "timestamp,replicas,replicas_prontas,hpa_metrica_atual,hpa_replicas_desejadas,vpa_cpu,vpa_mem" > "$ESCALA"

echo "Coletando $APP a cada ${INTERVALO}s em $DIR (Ctrl+C para parar)"

while true; do
  TS=$(date +%s)

  # Uso atual (Metrics Server): "nome 123m 456Mi" -> "nome 123 456"
  USO=$(kubectl top pods -l app="$APP" --no-headers 2>/dev/null | sed 's/m / /; s/Mi$//')

  # Recursos efetivos de cada pod (status reflete o redimensionamento in-place)
  kubectl get pods -l app="$APP" -o jsonpath='{range .items[*]}{.metadata.name},{.status.containerStatuses[0].resources.requests.cpu},{.status.containerStatuses[0].resources.requests.memory},{.status.containerStatuses[0].resources.limits.cpu},{.status.containerStatuses[0].resources.limits.memory},{.status.containerStatuses[0].ready},{.status.containerStatuses[0].restartCount}{"\n"}{end}' \
  | while IFS=, read -r POD RC RM LC LM PRONTO REIN; do
      [ -z "$POD" ] && continue
      CPU=$(echo "$USO" | awk -v p="$POD" '$1 == p {print $2}')
      MEM=$(echo "$USO" | awk -v p="$POD" '$1 == p {print $3}')
      echo "$TS,$POD,$CPU,$MEM,$RC,$RM,$LC,$LM,$PRONTO,$REIN" >> "$PODS"
    done

  DEP=$(kubectl get deployment "$APP" -o jsonpath='{.status.replicas},{.status.readyReplicas}')
  HPA=$(kubectl get hpa "$APP-hpa" -o jsonpath='{.status.currentMetrics[0].resource.current.averageUtilization},{.status.desiredReplicas}' 2>/dev/null || echo ",")
  VPA=$(kubectl get vpa "$APP-vpa" -o jsonpath='{.status.recommendation.containerRecommendations[0].target.cpu},{.status.recommendation.containerRecommendations[0].target.memory}' 2>/dev/null || echo ",")
  echo "$TS,$DEP,$HPA,$VPA" >> "$ESCALA"

  sleep "$INTERVALO"
done
