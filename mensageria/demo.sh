#!/usr/bin/env bash
# Demonstração completa da atividade 2 (usada na gravação do vídeo).
# Uso, no Git Bash, dentro da pasta mensageria (com o Docker Desktop aberto):  bash demo.sh
export AWS_ACCESS_KEY_ID=x AWS_SECRET_ACCESS_KEY=x AWS_DEFAULT_REGION=us-east-1
E=http://localhost:9324
Q=$E/000000000000/guias
LOG="${TMPDIR:-/tmp}/consumidores-demo.log"

titulo() { echo; echo "=================================================================="; echo ">>> $1"; echo "=================================================================="; sleep 2; }
mostra() { echo; echo "\$ $1"; sleep 1; }
limpa_fila() { aws sqs purge-queue --queue-url "$Q" --endpoint-url "$E"; sleep 1; }

clear
echo "Rota Vital - mensageria: fila compativel com Amazon SQS (ElasticMQ local)"
echo "1 produtor, consumidores que geram a guia de transporte de cada requisicao"
sleep 3

titulo "0) Subindo a fila (ElasticMQ no Docker) e criando a fila 'guias'"
if ! docker ps --format '{{.Names}}' | grep -qx elasticmq; then
  mostra "docker run -d --rm --name elasticmq -p 9324:9324 softwaremill/elasticmq-native"
  docker run -d --rm --name elasticmq -p 9324:9324 softwaremill/elasticmq-native >/dev/null
  for i in $(seq 1 30); do curl -s -o /dev/null "$E" && break; sleep 1; done
fi
docker ps --filter name=elasticmq --format '    container {{.Names}}  {{.Status}}  {{.Ports}}'
mostra "aws sqs create-queue --queue-name guias --attributes VisibilityTimeout=15 --endpoint-url $E"
aws sqs create-queue --queue-name guias --attributes VisibilityTimeout=15 --endpoint-url "$E" >/dev/null
aws sqs get-queue-attributes --queue-url "$Q" --attribute-names VisibilityTimeout --endpoint-url "$E" \
  --query 'Attributes' --output text | sed 's/^/    VisibilityTimeout = /; s/$/ s/'
limpa_fila
sleep 3

titulo "1) UM consumidor + produtor (20 pedidos validos + 1 invalido)"
: > "$LOG"
tail -n +1 -f "$LOG" & TAIL=$!
mostra "python consumidor.py      # em segundo plano"
python -u consumidor.py >> "$LOG" 2>&1 & C1=$!
sleep 3
mostra "python produtor.py"
python produtor.py
echo "    (aguardando ~35 s para a mensagem invalida reaparecer...)"
sleep 35
kill $C1 $TAIL 2>/dev/null; wait $C1 $TAIL 2>/dev/null
echo
echo "-> As 20 guias foram geradas. A invalida nao foi apagada: a cada ~15 s (visibility timeout)"
echo "   ela volta para a fila e o ApproximateReceiveCount aumenta."
sleep 5

titulo "2) DOIS consumidores + produtor"
limpa_fila
# um log por consumidor (no Windows, dois processos no mesmo arquivo sobrescrevem as linhas um do outro)
LA="${LOG%.log}-A.log"; LB="${LOG%.log}-B.log"
: > "$LA"; : > "$LB"
tail -q -n +1 -f "$LA" "$LB" & TAIL=$!
mostra "python consumidor.py      # consumidor A"
python -u consumidor.py > "$LA" 2>&1 & CA=$!
mostra "python consumidor.py      # consumidor B"
python -u consumidor.py > "$LB" 2>&1 & CB=$!
sleep 3
mostra "python produtor.py"
python produtor.py
sleep 8
kill $CA $CB $TAIL 2>/dev/null; wait $CA $CB $TAIL 2>/dev/null

echo; echo "Resumo - guias geradas por PID:"
cat "$LA" "$LB" | grep " guia " | awk '{print $1}' | sort | uniq -c | awk '{printf "    PID %s: %s mensagens\n", $2, $1}'
echo; echo "Guias de cada consumidor, na ordem em que cada um processou:"
for f in "$LA" "$LB"; do
  grep " guia " "$f" | awk 'NR==1{printf "    PID %s:", $1} {sub("G-R-","",$3); printf " %s", $3} END{print ""}'
done
sleep 6

titulo "Fim da demonstracao"
limpa_fila
