# Perfil de carga em estágios para o Locust, lido da variável STAGES.
#
# STAGES="duração:usuários,duração:usuários,..."  (duração em segundos)
#   ex.: STAGES="300:20"                    -> 20 usuários fixos por 5 min
#        STAGES="120:5,300:20,300:50,300:5" -> sobe em degraus e volta a baixar
#
# SPAWN_RATE (opcional, padrão 5): usuários adicionados/removidos por segundo
# na transição entre estágios.
import os

from locust import LoadTestShape


def _ler_estagios():
    estagios, fim = [], 0
    for parte in os.environ["STAGES"].split(","):
        duracao, usuarios = parte.split(":")
        fim += int(duracao)
        estagios.append((fim, int(usuarios)))
    return estagios


class Estagios(LoadTestShape):
    estagios = _ler_estagios()
    spawn_rate = float(os.getenv("SPAWN_RATE", "5"))

    def tick(self):
        tempo = self.get_run_time()
        for fim, usuarios in self.estagios:
            if tempo < fim:
                return usuarios, self.spawn_rate
        return None  # fim do teste
