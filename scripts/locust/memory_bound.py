# Carga da aplicação memory-bound.
# Diferente do Roteiro 2: 'enesimo' entre 10 e 20 milhões (vetores de 76 a 153 MB,
# o máximo aceito pela aplicação é 20 milhões). Com valores pequenos o vetor é
# liberado quase na hora e o teste mede só CPU/GC, não memória.
import os
import random

from locust import HttpUser, between, task

if os.getenv("STAGES"):
    from estagios import Estagios  # noqa: F401


class ApiUser(HttpUser):
    wait_time = between(1, 2)

    @task
    def consultar_estatisticas(self):
        enesimo = random.randint(10_000_000, 20_000_000)
        with self.client.get(
            f"/v1/main/estatisticas?enesimo={enesimo}",
            name="/v1/main/estatisticas",
            catch_response=True,
        ) as response:
            if response.status_code != 200:
                response.failure(f"Erro HTTP {response.status_code}")
