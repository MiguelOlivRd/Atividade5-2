#!/usr/bin/env python3
"""Gera os gráficos e a tabela-resumo dos experimentos de HPA e VPA.

Executar na máquina onde estão os resultados, na raiz do repositório:
    pip install matplotlib        (ou: ~/locust-venv/bin/pip install matplotlib)
    python3 scripts/14-graficos.py

Lê resultados/<caso>/ (CSVs do Locust, pods.csv e escala.csv) dos casos
concluídos (com o arquivo OK). Ignora as pastas de ensaio, piloto e falha.

Gera em resultados/graficos/:
    <caso>.png              comportamento de um caso ao longo do tempo
    comparacao_<app>.png    as 4 configurações de uma aplicação lado a lado
    evolucao_<app>.png      as 4 configurações ao longo do tempo
    resumo.csv              números de cada caso (os mesmos dos gráficos)
"""
import csv
import math
import re
import statistics
import sys
from pathlib import Path

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402
from matplotlib.ticker import FixedLocator, FuncFormatter, MaxNLocator, NullFormatter  # noqa: E402

RAIZ = Path(__file__).resolve().parent.parent
RESULTADOS = RAIZ / "resultados"
SAIDA = RESULTADOS / "graficos"

APPS = {"cpu": "cpu-bound", "io": "io-bound", "mem": "memory-bound"}
CONFIGS = {  # ordem fixa: cada configuração tem sempre a mesma cor
    "hpa_agressiva": "HPA agressiva",
    "hpa_conservadora": "HPA conservadora",
    "vpa_inplace": "VPA InPlaceOrRecreate",
    "vpa_recreate": "VPA Recreate",
}
CURTOS = {"hpa_agressiva": "HPA\nagressiva", "hpa_conservadora": "HPA\nconservadora",
          "vpa_inplace": "VPA\nInPlace", "vpa_recreate": "VPA\nRecreate"}
CORES = ["#257de0", "#f47230", "#00b894", "#f2a600"]
TEXTO, TEXTO_2, GRADE = "#191919", "#666666", "#e6e6e6"
JANELA = 30  # segundos: a série do Locust (1 ponto/s) é agrupada nessa janela

plt.rcParams.update({
    "font.size": 10, "axes.titlesize": 11, "axes.titleweight": "bold",
    "axes.titlelocation": "left", "axes.labelcolor": TEXTO_2,
    "axes.edgecolor": "#bbbbbb", "axes.spines.top": False,
    "axes.spines.right": False, "axes.grid": True, "grid.color": GRADE,
    "grid.linewidth": 0.8, "xtick.color": TEXTO_2, "ytick.color": TEXTO_2,
    "text.color": TEXTO, "lines.linewidth": 2, "legend.frameon": False,
    "legend.fontsize": 9, "savefig.dpi": 120, "savefig.bbox": "tight",
})


# ---------------------------------------------------------------- leitura

def cpu_nucleos(v):
    """'500m' -> 0.5 ; '1' -> 1.0 ; '' -> None"""
    v = (v or "").strip()
    if not v:
        return None
    return float(v[:-1]) / 1000 if v.endswith("m") else float(v)


UNIDADES_MEM = {"Ki": 2**10, "Mi": 2**20, "Gi": 2**30, "Ti": 2**40,
                "k": 1e3, "K": 1e3, "M": 1e6, "G": 1e9, "T": 1e12, "": 1}


def mem_gib(v):
    """'512Mi', '1Gi', '1836551791' (bytes) -> GiB ; '' -> None"""
    v = (v or "").strip()
    m = re.fullmatch(r"([0-9.]+)\s*([A-Za-z]*)", v)
    if not m:
        return None
    return float(m.group(1)) * UNIDADES_MEM[m.group(2)] / 2**30


def ler_csv(caminho):
    with open(caminho, newline="") as f:
        return list(csv.DictReader(f))


def numero(v):
    try:
        x = float(v)
    except (TypeError, ValueError):
        return math.nan
    return x


def ler_caso(pasta):
    info = dict(re.findall(r"(\w+)=(\S+)", (pasta / "info.txt").read_text()))
    inicio, fim = int(info["inicio"]), int(info["fim"])
    estagios = [tuple(map(int, e.split(":"))) for e in info["estagios"].split(",")]

    # Locust: série de 1 ponto/s (linha Aggregated), agrupada em janelas de JANELA s
    janelas = {}
    for l in ler_csv(pasta / "locust_stats_history.csv"):
        if l["Name"] != "Aggregated":
            continue
        j = (int(l["Timestamp"]) - inicio) // JANELA
        janelas.setdefault(j, []).append(l)
    # A vazão vem da contagem acumulada (e não da coluna Requests/s, que o
    # Locust repete quando nenhuma resposta chega). Percentil 0 ou N/A = nenhuma
    # resposta na janela do Locust: vira lacuna no gráfico.
    locust = []
    ant_req = ant_falha = 0
    for j in sorted(janelas):
        ls = janelas[j]
        p50 = [numero(l["50%"]) for l in ls if numero(l["50%"]) > 0]
        p95 = [numero(l["95%"]) for l in ls if numero(l["95%"]) > 0]
        req, falha = int(ls[-1]["Total Request Count"]), int(ls[-1]["Total Failure Count"])
        segs = int(ls[-1]["Timestamp"]) - int(ls[0]["Timestamp"]) + 1
        locust.append({
            "min": (j + 0.5) * JANELA / 60,
            "rps": (req - ant_req) / segs,
            "falhas": (falha - ant_falha) / segs,
            "p50": statistics.median(p50) / 1000 if p50 else math.nan,
            "p95": statistics.median(p95) / 1000 if p95 else math.nan,
        })
        ant_req, ant_falha = req, falha

    # Cluster: soma dos pods em execução (com métrica) em cada amostra
    amostras = {}
    reinicios = {}
    for l in ler_csv(pasta / "pods.csv"):
        uso = cpu_nucleos(l["cpu_m"] and l["cpu_m"] + "m")
        if uso is None:
            continue  # pod ainda sem métrica (criando/terminando)
        a = amostras.setdefault(int(l["timestamp"]), dict(cpu=0, mem=0, req_cpu=0, req_mem=0))
        a["cpu"] += uso
        a["mem"] += mem_gib(l["mem_mi"]) or 0
        a["req_cpu"] += cpu_nucleos(l["req_cpu"]) or 0
        a["req_mem"] += mem_gib(l["req_mem"]) or 0
        reinicios[l["pod"]] = max(reinicios.get(l["pod"], 0), int(l["reinicios"] or 0))
    pods = [dict(min=(t - inicio) / 60, **a) for t, a in sorted(amostras.items())]
    nomes_pods = set(reinicios)

    escala = []
    for l in ler_csv(pasta / "escala.csv"):
        escala.append({
            "min": (int(l["timestamp"]) - inicio) / 60,
            "prontas": numero(l["replicas_prontas"] or 0),  # vazio = nenhum pod pronto
            "hpa": numero(l["hpa_replicas_desejadas"]) if l["hpa_metrica_atual"] else math.nan,
            "vpa_cpu": cpu_nucleos(l["vpa_cpu"]) or math.nan,
            "vpa_mem": mem_gib(l["vpa_mem"]) or math.nan,
        })

    total = next(l for l in ler_csv(pasta / "locust_stats.csv") if l["Name"] == "Aggregated")
    reqs, falhas = int(total["Request Count"]), int(total["Failure Count"])
    durante = [p for p in pods if 0 <= p["min"] <= (fim - inicio) / 60]
    resumo = {
        "requisicoes": reqs,
        "falhas": falhas,
        "falhas_pct": 100 * falhas / reqs if reqs else 0,
        "vazao_rps": numero(total["Requests/s"]),
        "mediana_s": numero(total["50%"]) / 1000,
        "p95_s": numero(total["95%"]) / 1000,
        "cpu_req_media": statistics.mean(p["req_cpu"] for p in durante),
        "mem_req_media_gib": statistics.mean(p["req_mem"] for p in durante),
        "cpu_uso_medio": statistics.mean(p["cpu"] for p in durante),
        "mem_uso_medio_gib": statistics.mean(p["mem"] for p in durante),
        "replicas_max": int(max(e["prontas"] for e in escala)),
        # amostras de 15 s sem nenhum pod pronto durante a carga (Service sem destino)
        "seg_sem_pod_pronto": 15 * sum(1 for e in escala
                                       if e["prontas"] == 0 and 0 <= e["min"] <= (fim - inicio) / 60),
        "pods_diferentes": len(nomes_pods),
        "reinicios_containers": sum(reinicios.values()),
    }
    return dict(locust=locust, pods=pods, escala=escala, estagios=estagios,
                duracao=(fim - inicio) / 60, resumo=resumo)


# ---------------------------------------------------------------- gráficos

def eixo_segundos(ax):
    """Eixo logarítmico com marcas legíveis (0,1 s, 1 s, 10 s...)."""
    ax.set_yscale("log")
    ax.yaxis.set_major_locator(FixedLocator([0.1, 0.2, 0.5, 1, 2, 5, 10, 20, 50, 100, 200]))
    ax.yaxis.set_major_formatter(FuncFormatter(lambda v, _p: f"{v:g} s".replace(".", ",")))
    ax.yaxis.set_minor_formatter(NullFormatter())


def marcar_estagios(ax, caso, rotular=False):
    """Linhas verticais nas trocas de carga e faixa cinza no pós-teste."""
    t = 0
    for dur, usuarios in caso["estagios"]:
        if t > 0:
            ax.axvline(t / 60, color="#c8c8c8", lw=1, ls=":", zorder=0)
        if rotular:
            ax.text((t + dur / 2) / 60, 1.02, str(usuarios), ha="center",
                    va="bottom", transform=ax.get_xaxis_transform(),
                    color=TEXTO_2, fontsize=9)
        t += dur
    ax.axvspan(caso["duracao"], ax.get_xlim()[1], color="#f3f3f3", zorder=0, lw=0)


def eixo_x(ax, caso):
    fim = max([p["min"] for p in caso["pods"]] + [caso["duracao"]])
    ax.set_xlim(-0.5, fim + 0.25)


def serie(dados, chave):
    return [d["min"] for d in dados], [d[chave] for d in dados]


def grafico_caso(nome, caso, app, config):
    fig, axs = plt.subplots(5, 1, figsize=(10, 12), sharex=True,
                            gridspec_kw=dict(hspace=0.45))
    for ax in axs:
        eixo_x(ax, caso)

    ax = axs[0]
    ax.plot(*serie(caso["locust"], "rps"), color=CORES[0], label="requisições/s")
    if any(d["falhas"] > 0 for d in caso["locust"]):
        ax.plot(*serie(caso["locust"], "falhas"), color=CORES[1], label="falhas/s")
    ax.set_title("Vazão  (números acima: usuários simultâneos)", pad=18)
    ax.set_ylabel("req/s")
    ax.set_ylim(bottom=0)

    ax = axs[1]
    ax.plot(*serie(caso["locust"], "p50"), color=CORES[0], label="mediana")
    ax.plot(*serie(caso["locust"], "p95"), color=CORES[1], label="percentil 95")
    eixo_segundos(ax)
    ax.set_title("Tempo de resposta (escala logarítmica)")

    for ax, uso, req, vpa, titulo, unidade in (
        (axs[2], "cpu", "req_cpu", "vpa_cpu", "CPU (soma dos pods)", "núcleos"),
        (axs[3], "mem", "req_mem", "vpa_mem", "Memória (soma dos pods)", "GiB"),
    ):
        ax.plot(*serie(caso["pods"], uso), color=CORES[0], label="uso")
        ax.step(*serie(caso["pods"], req), where="post", color=CORES[1], label="requisitado (requests)")
        if any(not math.isnan(e[vpa]) for e in caso["escala"]):
            ax.step(*serie(caso["escala"], vpa), where="post", color=CORES[2], ls="--",
                    label="recomendação do VPA (por pod)")
        ax.set_title(titulo)
        ax.set_ylabel(unidade)
        ax.set_ylim(bottom=0)

    ax = axs[4]
    ax.step(*serie(caso["escala"], "prontas"), where="post", color=CORES[0], label="réplicas prontas")
    if any(not math.isnan(e["hpa"]) for e in caso["escala"]):
        ax.step(*serie(caso["escala"], "hpa"), where="post", color=CORES[1], ls="--",
                label="desejadas pelo HPA")
    ax.set_title("Réplicas")
    ax.set_ylim(0, max(e["prontas"] for e in caso["escala"]) + 1)
    ax.yaxis.set_major_locator(MaxNLocator(integer=True))
    ax.set_xlabel("minutos desde o início do teste (faixa cinza: após o fim da carga)")

    for i, ax in enumerate(axs):
        marcar_estagios(ax, caso, rotular=(i == 0))
        ax.legend(loc="upper left", bbox_to_anchor=(1.01, 1), borderaxespad=0)

    r = caso["resumo"]
    fig.suptitle(f"{app} · {config}", x=0.125, ha="left", y=0.975,
                 fontsize=14, fontweight="bold")
    fig.text(0.125, 0.945,
             f"{r['requisicoes']} requisições · {r['falhas']} falhas ({r['falhas_pct']:.1f}%) · "
             f"mediana {r['mediana_s']:.2f} s · p95 {r['p95_s']:.1f} s · "
             f"{r['vazao_rps']:.1f} req/s · até {r['replicas_max']} réplicas",
             color=TEXTO_2, fontsize=10)
    fig.savefig(SAIDA / f"{nome}.png")
    plt.close(fig)


def grafico_comparacao(app, casos):
    """Barras: uma por configuração, um painel por métrica."""
    metricas = [
        ("mediana_s", "Tempo de resposta mediano (s)", "{:.2f}"),
        ("p95_s", "Tempo de resposta p95 (s)", "{:.1f}"),
        ("vazao_rps", "Vazão média (req/s)", "{:.2f}"),
        ("falhas_pct", "Requisições com falha (%)", "{:.1f}"),
        ("cpu_req_media", "CPU requisitada, média (núcleos)", "{:.2f}"),
        ("mem_req_media_gib", "Memória requisitada, média (GiB)", "{:.2f}"),
    ]
    rotulos = [CURTOS[c] for c in casos]
    cores = [CORES[list(CONFIGS).index(c)] for c in casos]
    fig, axs = plt.subplots(2, 3, figsize=(15, 7.5), gridspec_kw=dict(hspace=0.55, wspace=0.3))
    for ax, (chave, titulo, fmt) in zip(axs.flat, metricas):
        valores = [casos[c]["resumo"][chave] for c in casos]
        barras = ax.bar(range(len(valores)), valores, color=cores, width=0.6)
        ax.bar_label(barras, [fmt.format(v).replace(".", ",") for v in valores],
                     padding=3, fontsize=10)
        ax.set_title(titulo)
        ax.set_xticks(range(len(valores)), rotulos, fontsize=9)
        ax.set_ylim(0, max(valores) * 1.2 or 1)
        ax.grid(False)
        ax.set_yticks([])
        ax.spines["left"].set_visible(False)
    fig.suptitle(f"{app} · comparação das configurações (valores do teste inteiro)",
                 x=0.125, ha="left", fontsize=14, fontweight="bold")
    fig.savefig(SAIDA / f"comparacao_{app}.png")
    plt.close(fig)


def grafico_evolucao(app, casos):
    """Linhas: as configurações sobrepostas ao longo do tempo."""
    fig, axs = plt.subplots(3, 1, figsize=(10, 9), sharex=True, gridspec_kw=dict(hspace=0.4))
    qualquer = next(iter(casos.values()))
    fim = min(max(p["min"] for p in caso["pods"]) for caso in casos.values())
    for ax in axs:
        ax.set_xlim(-0.5, fim)
    for c, caso in casos.items():
        estilo = dict(color=CORES[list(CONFIGS).index(c)], label=CONFIGS[c],
                      ls=(0, (4, 2)) if c == "vpa_recreate" else "-")
        axs[0].plot(*serie(caso["locust"], "p50"), **estilo)
        axs[1].step(*serie(caso["pods"], "req_cpu"), where="post", **estilo)
        axs[2].step(*serie(caso["pods"], "req_mem"), where="post", **estilo)
    eixo_segundos(axs[0])
    axs[0].set_title("Tempo de resposta mediano, escala log.  (números acima: usuários)", pad=18)
    axs[1].set_title("CPU requisitada (soma dos pods)")
    axs[1].set_ylabel("núcleos")
    axs[2].set_title("Memória requisitada (soma dos pods)")
    axs[2].set_ylabel("GiB")
    axs[2].set_xlabel("minutos desde o início do teste (faixa cinza: após o fim da carga)")
    for i, ax in enumerate(axs):
        if i:
            ax.set_ylim(bottom=0)
        marcar_estagios(ax, qualquer, rotular=(i == 0))
    axs[0].legend(loc="upper left", bbox_to_anchor=(1.01, 1), borderaxespad=0)
    fig.suptitle(f"{app} · configurações ao longo do teste", x=0.125, ha="left",
                 y=0.96, fontsize=14, fontweight="bold")
    fig.savefig(SAIDA / f"evolucao_{app}.png")
    plt.close(fig)


# ---------------------------------------------------------------- principal

def main():
    padrao = re.compile(r"(cpu|io|mem)_(" + "|".join(CONFIGS) + r")")
    pastas = sorted(p for p in RESULTADOS.iterdir()
                    if p.is_dir() and padrao.fullmatch(p.name) and (p / "OK").exists())
    if not pastas:
        sys.exit(f"Nenhum caso concluído em {RESULTADOS}")
    SAIDA.mkdir(exist_ok=True)

    todos = {}
    for pasta in pastas:
        prefixo, config = padrao.fullmatch(pasta.name).groups()
        caso = ler_caso(pasta)
        todos.setdefault(APPS[prefixo], {})[config] = caso
        grafico_caso(pasta.name, caso, APPS[prefixo], CONFIGS[config])
        print(f"ok  {pasta.name}")

    linhas = []
    for prefixo, app in APPS.items():
        casos = todos.get(app)
        if not casos:
            continue
        casos = {c: casos[c] for c in CONFIGS if c in casos}  # ordem fixa
        grafico_comparacao(app, casos)
        grafico_evolucao(app, casos)
        for c, caso in casos.items():
            linhas.append({"app": app, "configuracao": CONFIGS[c], **caso["resumo"]})

    with open(SAIDA / "resumo.csv", "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=list(linhas[0]))
        w.writeheader()
        for l in linhas:
            w.writerow({k: round(v, 3) if isinstance(v, float) else v for k, v in l.items()})
    print(f"Gráficos e resumo.csv em {SAIDA}")


if __name__ == "__main__":
    main()
