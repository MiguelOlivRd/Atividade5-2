#!/bin/bash
# Instala o Vertical Pod Autoscaler (VPA) 1.8.1.
# Executar dentro da VM atv5-grupo5, depois do 07-install-metrics-server.sh.
#
# O VPA não faz parte do Kubernetes: vem do repositório kubernetes/autoscaler.
# O hack/vpa-up.sh cria os CRDs, o RBAC, o certificado do webhook e os três
# componentes em kube-system: vpa-recommender, vpa-updater e vpa-admission-controller.
#
# Para remover: cd ~/autoscaler/vertical-pod-autoscaler && ./hack/vpa-down.sh
set -e

VPA_VERSION=1.8.1

if [ ! -d ~/autoscaler ]; then
  git clone --depth 1 --branch "vertical-pod-autoscaler-$VPA_VERSION" \
    https://github.com/kubernetes/autoscaler.git ~/autoscaler
fi

cd ~/autoscaler/vertical-pod-autoscaler
./hack/vpa-up.sh

for c in vpa-recommender vpa-updater vpa-admission-controller; do
  kubectl -n kube-system rollout status "deployment/$c" --timeout=180s
done

kubectl get crd | grep verticalpodautoscaler
kubectl -n kube-system get pods | grep vpa-
