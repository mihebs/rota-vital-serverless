# Atividade individual 2 — Mensageria (Rota Vital)

Fila compatível com o Amazon SQS, um produtor e dois consumidores, gerando a guia de transporte
de cada requisição do Rota Vital.

**Caminho escolhido:** Caminho A — ElasticMQ local (Docker), mesma API do Amazon SQS.

## Pré-requisitos

- Docker Desktop
- AWS CLI v2
- Python 3.12+ e boto3 (`pip install -r requirements.txt`)

No Windows, os comandos abaixo foram rodados no Git Bash.

## Como rodar

**1. Subir a fila** (deixar este terminal aberto):

```bash
docker run --rm -p 9324:9324 softwaremill/elasticmq-native
```

**2. Criar a fila `guias` com visibility timeout de 15 s** (outro terminal):

```bash
export AWS_ACCESS_KEY_ID=x AWS_SECRET_ACCESS_KEY=x AWS_DEFAULT_REGION=us-east-1
aws sqs create-queue --queue-name guias --attributes VisibilityTimeout=15 \
    --endpoint-url http://localhost:9324
```

As credenciais `x` são falsas: o ElasticMQ aceita qualquer valor, mas a CLI exige que existam.

**3. Um consumidor:**

```bash
python consumidor.py      # terminal 1
python produtor.py        # terminal 2
```

Esperado: as 20 guias (`G-R-001` … `G-R-020`) são geradas e a mensagem inválida reaparece a
cada ~15 s com `ApproximateReceiveCount` aumentando.

**4. Dois consumidores:** parar tudo (Ctrl+C), abrir dois terminais com `python consumidor.py`
(cada um mostra o seu PID) e rodar `python produtor.py` de novo.

## Resultados observados

Rodada gravada no vídeo (`bash demo.sh`), em 28/11/2026:

- **Um consumidor (PID 7352):** as 20 guias (`G-R-001` … `G-R-020`) foram geradas na ordem de envio.
- **Dois consumidores:** PID 2788 processou 10 mensagens (001, 003, 005 … 019); PID 15748 processou
  10 mensagens (002, 004, 006 … 020). Cada um manteve a ordem da sua parte, mas no conjunto a ordem
  ficou intercalada entre os dois processos.
- **Mensagem inválida:** com um consumidor, reapareceu às 17:43:54, 17:44:09 e 17:44:24
  (ReceiveCount 1, 2, 3), ou seja, a cada 15 s, o visibility timeout configurado. Com dois
  consumidores, foi recebida pelo PID 2788 às 17:44:46 (ReceiveCount 1).

Saída completa do terminal em
[`evidencias/saida-da-gravacao-do-video.txt`](evidencias/saida-da-gravacao-do-video.txt).
O roteiro da demonstração está em [`demo.sh`](demo.sh).

## Perguntas

**1. Por que o consumidor só apaga a mensagem depois de processar? O que aconteceria se apagasse antes?**  
Quando o consumidor puxa uma mensagem no SQS, ela não sai da fila automaticamente, só fica escondida por um tempo. O `delete_message` funciona como um aviso de que deu tudo certo e a fila já pode descartar aquele pedido. Se o código apagasse a mensagem logo que recebesse e acontecesse algum erro no meio do caminho (como o script cair ou dar timeout), o pedido sumiria da fila e a guia do hospital nunca seria gerada. Deixando para apagar só no final, se der qualquer problema a mensagem volta para a fila e outro consumidor tenta de novo, exatamente como rolou com a mensagem inválida no meu teste.

**2. Com dois consumidores, como as mensagens se dividiram? A ordem foi mantida? O que a documentação do SQS diz sobre ordem nas filas padrão?**  
Nos meus testes, as 20 mensagens foram divididas meio a meio: o processo com PID 2788 pegou as ímpares (001, 003 até a 019) e o PID 15748 pegou as pares (002, 004 até a 020). Cada mensagem foi atendida por apenas um consumidor, ou seja, a fila divide a carga sem duplicar o trabalho.

A ordem geral não foi mantida. Como os dois terminais rodam em paralelo, os prints saíram intercalados (001, 003, 002, 004, 005...). Mesmo que dentro de cada terminal tenha seguido uma sequência crescente, isso não é regra. A documentação oficial do SQS explica que as filas padrão usam o modelo *best-effort ordering*: elas até tentam entregar na ordem de envio, mas não garantem nada e as mensagens podem chegar fora de sequência. Se a ordem exata for obrigatória, o ideal é usar uma fila FIFO.

**3. A fila padrão garante entrega pelo menos uma vez, e a mesma mensagem pode chegar duas vezes. O que isso exige do consumidor? Como vocês o tornariam idempotente?**  
Como a fila padrão trabalha com entrega *at-least-once* (pelo menos uma vez), o consumidor precisa ser idempotente. Na prática, isso quer dizer que se ele receber e processar a mesma mensagem duas vezes, o resultado final tem que ser o mesmo de processar uma vez só. No caso do Rota Vital, não podemos gerar duas guias duplicadas para o mesmo pedido do hospital.

Para resolver isso, eu usaria o `requisicaoId` como identificador único. Antes de gerar a guia, o consumidor consulta o banco de dados para ver se aquele ID já foi processado; se já existir, ele ignora a criação, só apaga a mensagem da fila e segue o fluxo. Para ficar 100% seguro contra concorrência (caso dois consumidores peguem a mensagem duplicada no mesmo milissegundo), o ideal é colocar uma restrição de chave única (*unique constraint*) na coluna do `requisicaoId` direto no banco.

**4. Expliquem o visibility timeout com o que viram na mensagem inválida. Para que serve uma DLQ?**  
O visibility timeout é o tempo que a fila esconde uma mensagem dos outros consumidores enquanto alguém está tentando processá-la. Na minha fila, configurei esse tempo para 15 segundos. Quando a mensagem sem `requisicaoId` chegou, o código deu erro, caiu no `except` e não chamou o `delete_message`. Assim que os 15 segundos passaram sem ninguém apagar a mensagem, a fila a liberou de novo. Dá para ver isso claro nos horários do terminal: ela voltou às 17:43:54, 17:44:09 e 17:44:24 (cravado de 15 em 15 segundos), com o `ApproximateReceiveCount` subindo para 1, 2 e 3.

O problema é que uma mensagem com erro de formato nunca vai passar e ficaria nesse loop infinito gastando processamento à toa (o que chamam de *poison message*). É aí que entra a DLQ (Dead-Letter Queue): ela funciona como uma fila de quarentena. Configurando um limite de tentativas (`maxReceiveCount`, por exemplo, 3 vezes), o próprio SQS tira a mensagem problemática da fila principal e joga na DLQ, deixando o fluxo livre para os pedidos válidos e guardando o erro lá para a gente analisar depois.

**5. No Rota Vital, qual a diferença entre o hospital chamar a emissão de guia diretamente (síncrono) e passar por uma fila (assíncrono)? O que se ganha e o que se perde?**  
No modelo síncrono, o sistema do hospital faz a requisição direta para o serviço de guias e fica travado esperando a resposta na hora. É mais simples de implementar e o retorno é imediato, mas cria uma dependência forte: se o serviço de guias cair, ficar lento ou sobrecarregado, o sistema do hospital trava ou dá erro junto.

No modelo assíncrono (com fila), o hospital só joga o pedido na fila e já fica livre para continuar operando, enquanto os consumidores vão gerando as guias no ritmo deles.

- **O que se ganha:** desacoplamento (se o consumidor cair, os pedidos ficam salvos na fila esperando ele voltar), absorção de picos (se 500 hospitais pedirem guias ao mesmo tempo, a fila segura o tranco sem derrubar o servidor), facilidade para escalar (basta subir mais consumidores em paralelo, como fiz nos testes) e retentativas automáticas em caso de falha.
- **O que se perde:** o hospital não recebe a guia na mesma hora (precisa consultar o status depois ou receber uma notificação), a arquitetura ganha mais complexidade para manter e monitorar, e o código exige tratamento extra para lidar com mensagens fora de ordem ou duplicadas.

Pensando no contexto do Rota Vital, que lida com transporte de bolsas de sangue, perder um pedido porque o servidor piscou é um risco inaceitável. Vale muito mais a pena usar a fila para garantir que nenhuma requisição se perca, mesmo que a guia leve alguns segundos a mais para ficar pronta.

## Vídeo

Enviado como anexo na própria atividade do Google Classroom ("Atividade individual 2: Mensageria").
O roteiro executado na gravação é o [`demo.sh`](demo.sh).

## Uso de IA

- **Ferramenta:** Claude (Claude Code)
- **Finalidade:**
  - Me ajudou a instalar e configurar o ambiente, que eu não tinha: Docker Desktop, WSL, AWS CLI e as dependências do Python.
  - Gerou o roteiro de demonstração ([`demo.sh`](demo.sh)) que executei para gravar o vídeo.
  - Preencheu a seção "Resultados observados" com os dados da saída da gravação.
- **Como validei:** rodei e gravei a demonstração no meu computador, conferi os números do README (PIDs, quantidade
  de mensagens e horários) com a saída do terminal em `evidencias/` e consultei a documentação do Amazon SQS.
