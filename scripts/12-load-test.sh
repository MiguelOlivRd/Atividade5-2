#!/bin/bash
# Executa um teste de carga com o Locust (sem interface) contra o Load Balancer.
# Executar na máquina geradora de carga, na raiz do repositório.
#
# Uso: ./scripts/12-load-test.sh <app> <nome_do_experimento> <estagios>
#   <app>       cpu-bound | io-bound | memory-bound
#   <estagios>  "duração_s:usuários,..." (ver scripts/locust/estagios.py)
#
# Ex.: ./scripts/12-load-test.sh cpu-bound cpu_hpa_agressiva "120:5,300:20,300:50,300:5"
#
# Variáveis opcionais: LB (IP do Load Balancer), SPAWN_RATE, CPU_BOUND_LIMIT.
# Resultados em resultados/<nome_do_experimento>/ (CSVs e relatório HTML do Locust).
set -e

APP=$1
NOME=$2
STAGES=$3
LB=${LB:-10.5.8.242}

case "$APP" in
  cpu-bound)    PORTA=5101; ARQ=cpu_bound.py ;;
  io-bound)     PORTA=5102; ARQ=io_bound.py ;;
  memory-bound) PORTA=5103; ARQ=memory_bound.py ;;
  *) echo "Uso: $0 <cpu-bound|io-bound|memory-bound> <nome> <estagios>"; exit 1 ;;
esac
if [ -z "$NOME" ] || [ -z "$STAGES" ]; then
  echo "Uso: $0 <app> <nome_do_experimento> <estagios>"
  exit 1
fi

LOCUST=locust
[ -x ~/locust-venv/bin/locust ] && LOCUST=~/locust-venv/bin/locust

DIR=resultados/$NOME
mkdir -p "$DIR"

echo "app=$APP estagios=$STAGES lb=$LB:$PORTA inicio=$(date +%s)" > "$DIR/info.txt"

STAGES="$STAGES" "$LOCUST" -f "scripts/locust/$ARQ" --headless \
  --host "http://$LB:$PORTA" \
  --csv "$DIR/locust" --csv-full-history \
  --html "$DIR/locust.html" \
  --exit-code-on-error 0  # requisições com falha (ex.: pod reiniciando) fazem parte do resultado

echo "fim=$(date +%s)" >> "$DIR/info.txt"
echo "Resultados em $DIR"
