#!/bin/bash
# Executa os 12 experimentos (3 aplicações x 4 configurações) sem intervenção.
# Executar na máquina geradora de carga, na raiz do repositório, conectado à VPN,
# de preferência dentro do tmux (a execução continua se o terminal fechar).
# Na VM o repositório precisa estar em ~/Atividade5-2.
#
# Uso:
#   ./scripts/13-executar-experimentos.sh            # os 12 experimentos (~6h30)
#   ENSAIO=1 ./scripts/13-executar-experimentos.sh   # ensaio curto: 2 casos, ~20 min
#
# Cada caso:
#   1. VM: remove HPAs/VPAs, volta a aplicação ao estado inicial (09-reset-app.sh)
#      e apaga o histórico do recomendador do VPA, para um caso não influenciar o outro
#   2. aqui: confere se a aplicação responde pelo Load Balancer
#   3. VM: aplica o HPA ou VPA do caso e inicia a coleta (10-collect-metrics.sh)
#   4. aqui: gera a carga com o Locust (12-load-test.sh)
#   5. espera RESFRIAMENTO segundos (registra a redução de réplicas/recursos)
#   6. VM: para a coleta; os CSVs são copiados para resultados/<caso>/
#   7. VM: remove o HPA/VPA do caso e volta a aplicação ao manifesto original
#
# Ponto de controle: um caso concluído deixa o arquivo resultados/<caso>/OK.
# Se a execução parar no meio, basta rodar de novo: os casos com OK são pulados.
# Um caso que falhou (ou em que a conexão com a VM caiu) é movido para
# resultados/<caso>.falha-<data-hora> e refeito na próxima execução.

# Reexecuta sob systemd-inhibit: a máquina não suspende durante os experimentos
if [ -z "$INIBIDO" ] && command -v systemd-inhibit >/dev/null; then
  INIBIDO=1 exec systemd-inhibit --what=sleep:idle --who="experimentos" \
    --why="testes de carga em andamento" "$0" "$@"
fi

VM_IP=${VM_IP:-10.5.9.127}
VM=ubuntu@$VM_IP
CHAVE=${CHAVE:-~/.ssh/chave-g5.pem}
LB=${LB:-10.5.8.242}
REPO_VM=Atividade5-2

if [ -n "$ENSAIO" ]; then
  PREFIXO=ensaio_
  ESTAGIOS="60:5,60:20,60:50"
  RESFRIAMENTO=120
  CASOS="cpu-bound:hpa:agressiva cpu-bound:vpa:inplace"
else
  PREFIXO=
  ESTAGIOS="120:5,180:20,240:50,180:5,240:50,180:5"
  RESFRIAMENTO=600
  CASOS=""
  for APP in cpu-bound io-bound memory-bound; do
    CASOS="$CASOS $APP:hpa:agressiva $APP:hpa:conservadora $APP:vpa:inplace $APP:vpa:recreate"
  done
fi

if [ ! -f scripts/12-load-test.sh ]; then
  echo "Executar na raiz do repositório"
  exit 1
fi
mkdir -p resultados

# Tudo o que aparece no terminal vai também para o log. O tee ignora Ctrl+C
# para registrar até o fim.
LOG=resultados/${PREFIXO}execucao.log
exec > >(trap '' INT TERM; exec tee -a "$LOG") 2>&1

# Impede duas execuções ao mesmo tempo (seriam dois Locusts no mesmo cluster)
exec 9> resultados/.execucao.lock
if ! flock -n 9; then
  echo "Já existe uma execução em andamento (resultados/.execucao.lock)"
  exit 1
fi

log() { echo "[$(date '+%F %T')] $*"; }

vm() {
  timeout "${TEMPO_MAX:-1200}" ssh -n -i "$CHAVE" -o BatchMode=yes -o ConnectTimeout=10 \
    -o ServerAliveInterval=15 -o ServerAliveCountMax=4 "$VM" "$@"
}

vm_acessivel() { timeout 5 bash -c "</dev/tcp/$VM_IP/22" 2>/dev/null; }

# Espera a VM (VPN) voltar, sem limite de tempo
esperar_conexao() {
  until vm_acessivel && vm true 2>/dev/null; do
    log "VM inacessível (VPN?). Nova tentativa em 60s"
    sleep 60
  done
}

# Roda em segundo plano durante o caso: registra quedas de conexão com a VM
# (3 falhas seguidas, ~30s), o que invalida o caso
monitorar_conexao() {
  local arquivo=$1 seguidas=0
  while true; do
    if vm_acessivel; then
      seguidas=0
    else
      seguidas=$((seguidas + 1))
      [ "$seguidas" -ge 3 ] && echo "$(date +%s) conexão com a VM caiu" >> "$arquivo"
    fi
    sleep 10
  done
}

nome_do_caso() {
  local curto=${1%%-*}
  [ "$curto" = memory ] && curto=mem
  echo "${PREFIXO}${curto}_$2_$3"
}

# Porta do Load Balancer e requisição leve de cada aplicação (as mesmas do 09)
url_teste() {
  case "$1" in
    cpu-bound)    echo "5101/v1/cpu_bound/primos?enesimo=1000" ;;
    io-bound)     echo "5102/v1/io_bound/arquivo" ;;
    memory-bound) echo "5103/v1/main/estatisticas?enesimo=1000" ;;
  esac
}

# Interrompido no meio de um caso (Ctrl+C): para o monitor e a coleta na VM
MONITOR=
encerrar() {
  if [ -n "$MONITOR" ]; then
    kill "$MONITOR" 2>/dev/null
    TEMPO_MAX=30 vm "pkill -f '^/bin/bash \./scripts/[1]0-collect-metrics'" 2>/dev/null
  fi
}
trap encerrar EXIT
trap 'exit 130' INT TERM

# Estado inicial. Remove HPAs/VPAs e pods com falha (ex.: despejados, que
# travariam a espera do 09), volta as três aplicações para 1 réplica e reinicia
# a do caso. Apaga o histórico do recomendador (checkpoints + reinício), senão o
# VPA começaria com a recomendação do caso anterior da mesma aplicação.
# O pkill só casa com o coletor (/bin/bash ./scripts/10-collect-metrics.sh ...);
# o '[1]0' evita casar com a linha de comando do próprio pkill.
preparar() {
  vm "cd $REPO_VM && pkill -f '^/bin/bash \./scripts/[1]0-collect-metrics' ; \
      kubectl delete hpa --all && kubectl delete vpa --all && \
      kubectl delete pods --field-selector=status.phase=Failed && \
      kubectl apply -f k8s/cpu-bound.yaml -f k8s/io-bound.yaml -f k8s/memory-bound.yaml && \
      ./scripts/09-reset-app.sh $1 && \
      kubectl delete verticalpodautoscalercheckpoints --all && \
      kubectl -n kube-system rollout restart deployment/vpa-recommender && \
      kubectl -n kube-system rollout status deployment/vpa-recommender --timeout=180s"
}

# Ao fim do caso: a aplicação volta ao manifesto original (1 réplica, recursos
# originais), para não ocupar o cluster durante os casos das outras aplicações
limpar() {
  local APP=$1 NOME=$2
  esperar_conexao
  if ! vm "cd $REPO_VM && kubectl delete hpa $APP-hpa --ignore-not-found && \
           kubectl delete vpa $APP-vpa --ignore-not-found && \
           kubectl apply -f k8s/$APP.yaml && \
           kubectl rollout restart deployment/$APP && \
           kubectl rollout status deployment/$APP --timeout=300s" > /dev/null; then
    log "$NOME: aviso, falha ao restaurar $APP (o próximo caso restaura de novo)"
  fi
}

# Passos 3 a 6. Retorna 0 se o caso é válido.
rodar_caso() {
  local APP=$1 NOME=$2 MANIFESTO=$3 DIR=$4

  # 3. Aplica a política e inicia a coleta na VM, em segundo plano. Só o
  #    coletor vai para o segundo plano (as chaves), e 5s depois o pods.csv
  #    precisa ter ao menos uma amostra além do cabeçalho.
  if ! vm "cd $REPO_VM && kubectl apply -f $MANIFESTO && \
           rm -rf ~/resultados/$NOME && mkdir -p ~/resultados && \
           { nohup setsid ./scripts/10-collect-metrics.sh $APP $NOME 15 \
               > ~/resultados/$NOME.coleta.log 2>&1 < /dev/null & } && \
           sleep 5 && awk 'END { exit NR < 2 }' ~/resultados/$NOME/pods.csv"; then
    log "$NOME: FALHA ao aplicar $MANIFESTO ou iniciar a coleta"
    return 1
  fi

  local QUEDAS=$DIR/quedas_de_conexao.txt
  monitorar_conexao "$QUEDAS" 9>&- &
  MONITOR=$!

  # 4. Carga (a saída do Locust vai para um arquivo, não para o log)
  log "$NOME: carga $ESTAGIOS"
  ./scripts/12-load-test.sh "$APP" "$NOME" "$ESTAGIOS" > "$DIR/saida_locust.log" 2>&1 9>&-
  local LOCUST_STATUS=$?

  # 5. Resfriamento
  log "$NOME: carga terminada (status $LOCUST_STATUS), registrando a redução por ${RESFRIAMENTO}s"
  sleep "$RESFRIAMENTO"
  kill "$MONITOR" 2>/dev/null

  # 6. Para a coleta e traz os CSVs
  esperar_conexao
  vm "pkill -f '^/bin/bash \./scripts/[1]0-collect-metrics'"
  MONITOR=
  if ! scp -i "$CHAVE" -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=15 \
         -o ServerAliveCountMax=4 "$VM:resultados/$NOME/*" "$DIR/"; then
    log "$NOME: FALHA ao copiar os CSVs da VM"
    return 1
  fi

  # Validação
  local LINHAS REQS FALHAS
  LINHAS=$(wc -l 2>/dev/null < "$DIR/pods.csv" || echo 0)
  read -r REQS FALHAS < <(awk -F, '$2 == "Aggregated" { print $3, $4 }' "$DIR/locust_stats.csv" 2>/dev/null)
  REQS=${REQS:-0}; FALHAS=${FALHAS:-0}
  log "$NOME: $REQS requisições, $FALHAS com falha; $LINHAS linhas em pods.csv"

  if [ "$LOCUST_STATUS" -ne 0 ]; then
    log "$NOME: FALHA no Locust (status $LOCUST_STATUS, ver $DIR/saida_locust.log)"
    return 1
  elif [ ! -f "$DIR/locust_stats_history.csv" ]; then
    log "$NOME: FALHA, o Locust não gerou o histórico"
    return 1
  elif [ "$REQS" -eq 0 ] || [ "$FALHAS" -eq "$REQS" ]; then
    log "$NOME: FALHA, nenhuma requisição teve sucesso (Load Balancer ou aplicação fora do ar?)"
    return 1
  elif [ "$LINHAS" -lt 10 ]; then
    log "$NOME: FALHA, coleta com só $LINHAS linhas"
    return 1
  elif [ -s "$QUEDAS" ]; then
    log "$NOME: FALHA, a conexão com a VM caiu durante o caso (ver $QUEDAS)"
    return 1
  fi
  return 0
}

executar_caso() {
  local APP=$1 TIPO=$2 POLITICA=$3
  local NOME DIR MANIFESTO
  NOME=$(nome_do_caso "$APP" "$TIPO" "$POLITICA")
  DIR=resultados/$NOME
  MANIFESTO=$TIPO/$APP-$TIPO-$POLITICA.yaml

  if [ -f "$DIR/OK" ]; then
    log "$NOME: já concluído, pulando"
    return 0
  fi
  if [ -d "$DIR" ]; then
    mv "$DIR" "$DIR.falha-$(date +%Y%m%d-%H%M%S)"
  fi

  esperar_conexao
  log "$NOME: início ($MANIFESTO)"

  # 1. Estado inicial (uma nova tentativa em caso de falha momentânea)
  if ! preparar "$APP"; then
    log "$NOME: falha ao preparar, nova tentativa em 60s"
    sleep 60
    esperar_conexao
    if ! preparar "$APP"; then
      log "$NOME: FALHA ao preparar a aplicação"
      return 1
    fi
  fi

  # 2. A aplicação responde pelo Load Balancer?
  local CODIGO
  CODIGO=$(curl -s -o /dev/null -w '%{http_code}' --max-time 60 "http://$LB:$(url_teste "$APP")")
  if [ "$CODIGO" != 200 ]; then
    log "$NOME: FALHA, o Load Balancer respondeu '$CODIGO' (esperado 200)"
    return 1
  fi

  mkdir -p "$DIR"
  if rodar_caso "$APP" "$NOME" "$MANIFESTO" "$DIR"; then
    touch "$DIR/OK"
    log "$NOME: OK"
  fi

  # 7. Restaura a aplicação, com o caso válido ou não
  limpar "$APP" "$NOME"
}

# Verificações iniciais
if [ ! -f "$CHAVE" ]; then
  log "Chave SSH não encontrada: $CHAVE"
  exit 1
fi
if [ ! -x ~/locust-venv/bin/locust ] && ! command -v locust >/dev/null; then
  log "Locust não encontrado (~/locust-venv/bin/locust)"
  exit 1
fi

DURACAO_CARGA=0
for ESTAGIO in ${ESTAGIOS//,/ }; do
  DURACAO_CARGA=$((DURACAO_CARGA + ${ESTAGIO%%:*}))
done
PENDENTES=0
for CASO in $CASOS; do
  IFS=: read -r APP TIPO POLITICA <<< "$CASO"
  [ -f "resultados/$(nome_do_caso "$APP" "$TIPO" "$POLITICA")/OK" ] || PENDENTES=$((PENDENTES + 1))
done
# ~4 min por caso para preparar e restaurar a aplicação
PREVISAO=$(date -d "+$(( PENDENTES * (DURACAO_CARGA + RESFRIAMENTO + 240) )) seconds" '+%F %H:%M')
log "Início: $PENDENTES casos pendentes, estágios $ESTAGIOS, resfriamento ${RESFRIAMENTO}s, término previsto ~$PREVISAO"

esperar_conexao
if ! vm "test -d $REPO_VM && kubectl get nodes >/dev/null && kubectl top nodes >/dev/null && \
         kubectl -n kube-system get deployment vpa-recommender >/dev/null"; then
  log "Verificação inicial falhou: repositório em ~/$REPO_VM, cluster, Metrics Server e VPA na VM"
  exit 1
fi
RELOGIO_VM=$(vm date +%s)
if [[ "$RELOGIO_VM" =~ ^[0-9]+$ ]]; then
  log "Diferença de relógio (aqui - VM): $(( $(date +%s) - RELOGIO_VM ))s"
fi

for CASO in $CASOS; do
  IFS=: read -r APP TIPO POLITICA <<< "$CASO"
  executar_caso "$APP" "$TIPO" "$POLITICA"
done

# Resumo
log "Resumo:"
FALTANDO=0
for CASO in $CASOS; do
  IFS=: read -r APP TIPO POLITICA <<< "$CASO"
  NOME=$(nome_do_caso "$APP" "$TIPO" "$POLITICA")
  if [ -f "resultados/$NOME/OK" ]; then
    log "  OK       $NOME"
  else
    log "  FALTANDO $NOME"
    FALTANDO=$((FALTANDO + 1))
  fi
done
if [ "$FALTANDO" -gt 0 ]; then
  log "Rode o script de novo para refazer os $FALTANDO casos que faltam."
  exit 1
fi
