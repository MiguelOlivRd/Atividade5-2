#!/bin/bash
# Instala o Metrics Server (pré-requisito do HPA e do VPA).
# Executar dentro da VM atv5-grupo5, como usuário ubuntu.
#
# O HPA e o VPA leem CPU e memória dos pods pela API metrics.k8s.io, servida
# pelo Metrics Server. Sem ele, o HPA mostra <unknown> e o VPA não recomenda nada.
set -e

# No Minikube o Metrics Server é um addon (já vem com --kubelet-insecure-tls)
minikube addons enable metrics-server

# O addon coleta a cada 60s, mas o HPA reavalia a cada 15s: voltamos para 15s,
# o padrão do Metrics Server. Um 'minikube start' desfaz isso; rodar de novo depois.
ARGS=$(kubectl -n kube-system get deployment metrics-server \
  -o jsonpath='{.spec.template.spec.containers[0].args}' \
  | sed 's/--metric-resolution=[0-9]*s/--metric-resolution=15s/')
kubectl -n kube-system patch deployment metrics-server --type=json \
  -p "[{\"op\":\"replace\",\"path\":\"/spec/template/spec/containers/0/args\",\"value\":$ARGS}]"

kubectl -n kube-system rollout status deployment/metrics-server --timeout=180s

until kubectl top nodes >/dev/null 2>&1; do
  echo "Aguardando as primeiras métricas..."
  sleep 10
done

kubectl top nodes
kubectl top pods
