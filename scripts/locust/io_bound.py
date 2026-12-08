# Carga da aplicação io-bound.
# Diferente do Roteiro 2: sem o parâmetro 'tamanho', que a aplicação ignora
# (toda requisição lê o arquivo inteiro de 100 MB).
import os

from locust import HttpUser, between, task

if os.getenv("STAGES"):
    from estagios import Estagios  # noqa: F401


class ApiUser(HttpUser):
    wait_time = between(1, 2)

    @task
    def ler_arquivo(self):
        with self.client.get(
            "/v1/io_bound/arquivo",
            name="/v1/io_bound/arquivo",
            catch_response=True,
        ) as response:
            if response.status_code != 200:
                response.failure(f"Erro HTTP {response.status_code}")
