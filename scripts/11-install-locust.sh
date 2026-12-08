#!/bin/bash
# Instala o Locust na máquina geradora de carga (NÃO na VM do cluster: o Locust
# disputaria CPU com as aplicações e distorceria as medições).
set -e

sudo apt update
sudo apt -y install python3-venv

python3 -m venv ~/locust-venv
~/locust-venv/bin/pip install --upgrade pip locust

~/locust-venv/bin/locust --version
