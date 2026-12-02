# Reprodução 07: análise oficial

Dos brutos de uma avaliação (guia 06) até os números das tabelas de resultados. São os comandos de
`analise-oficial/LEIAME.txt` da entrega de 08/11, com a semente e os parâmetros fixados em `ENTREGA-ANALISE.txt` antes
de rodar (`docs/relatorio-tecnico-final/09-rastreabilidade.md`, seção 9.4). Roda no hospedeiro ou na VM.

## 1. Ambiente

Python 3.12.6, numpy 2.2.0 e scipy 1.16.0 (as versões da análise oficial; `analysis/requirements.txt` só dá o mínimo).
Sempre `python -E -P`; os conferidores de biblioteca padrão rodam também com `-I`. Nunca gravar nos brutos.

```bash
python3 -m venv ~/venv-tcc && ~/venv-tcc/bin/pip install numpy==2.2.0 scipy==1.16.0
export PATH=~/venv-tcc/bin:$PATH
A=~/tcc/analysis                       # análise da tag (idêntica à de 4b96798)
V=~/tcc/docs/validacao-analise-oficial-2026-11-11
```

## 2. Integridade e cópia de trabalho

```bash
SFAT=<saida da avaliacao>/campanha-s3-fatorial
for d in $SFAT/exec-*/; do [ -f $d/MANIFEST.sha256 ] && (cd $d && sha256sum -c --quiet MANIFEST.sha256) || echo "sem MANIFEST ou DIVERGE: $d"; done
T=~/analise/trabalho/campanha-s3-fatorial; mkdir -p ~/analise/trabalho && cp -r $SFAT ~/analise/trabalho/
# manifestos: o principal é o manifesto-bracos.tsv sem a célula sem falha; o sem falha é o cabeçalho e essa célula
awk -F'\t' 'NR==1 || $2!="ASYNC-none"' $T/manifesto-bracos.tsv > $T/manifesto-principal.tsv
awk -F'\t' 'NR==1 || $2=="ASYNC-none"' $T/manifesto-bracos.tsv > $T/manifesto-semfalha.tsv
```

Os dois `awk` reproduzem byte a byte os manifestos oficiais (`93221466…` e `936445cd…`, conferido em 12/11 sobre o
`manifesto-bracos.tsv` oficial `843a2a6f…`). Os caminhos das execuções no manifesto são relativos à pasta dele.

## 3. Energia por execução

O *proxy* de energia converte a CPU medida pelo coletor de recursos (cgroup v2 por contêiner, `/proc/stat` da VM) em
energia, com potência máxima de 181 W (a da ficha do i5-14600KF) e razão de ociosidade 0,3 (central) e 0,5
(sensibilidade). Nas células com falha, recorta as fases pelos marcadores e pela convergência; na célula sem falha,
não.

```bash
tail -n +2 $T/manifesto-bracos.tsv | while IFS=$'\t' read -r bloco celula braco ex; do
  d=$T/$ex
  if [ "$celula" = ASYNC-none ]; then extra=(); else
    extra=(--marcadores $d/marcadores.txt --convergencia $d/convergencia-resumo-rep-001.json); fi
  python -E -P $A/energia_proxy.py --execucao $d --rep 1 --cenario S3 --w-recovery-s 191 --p-max-w 181 \
    --razoes-ocioso 0.3,0.5 "${extra[@]}" --saida $d/energia-rep-001.json || echo "ERRO $ex"
done
```

Na análise oficial nenhuma execução deu erro (`energia-erros.txt` vazio).

## 4. Comparação oficial

```bash
python -E -P $A/comparar_bracos.py --manifesto $T/manifesto-principal.tsv \
  --semente-boot 20261108 --delta-latencia 0.10 --delta 0.10 --w-analise-s 4 --w-recovery-s 191 \
  --celulas-teste ASYNC-F2 --celulas-descritivas ASYNC-F3,ASYNC-F1,ASYNC-F4 \
  --p-max-w 181 --razao-ocioso-central 0.3 --saida ~/analise/comparacao-principal.json
python -E -P $A/comparar_bracos.py --manifesto $T/manifesto-semfalha.tsv \
  --semente-boot 20261108 --delta-latencia 0.10 --delta 0.10 --w-analise-s 4 --w-recovery-s 191 \
  --celulas-descritivas ASYNC-none --fases antes \
  --p-max-w 181 --razao-ocioso-central 0.3 --saida ~/analise/comparacao-semfalha.json
```

Cada chamada grava o JSON e um `.md` ao lado. O que o `comparar_bracos.py` calcula, e onde está definido:

| Item | Como | Definição |
|---|---|---|
| Taxa V | pares distintos (sessão ou identidade, invariante) com ao menos uma detecção nas fases durante e recuperação, somando auditor *online*, sonda de *replay* e varredura final, por mil ações S3 | `analysis/apuracao_v.py`; relatório técnico, capítulo 6, seção 6.6 |
| Fases | antes, durante (antes e depois da divisão), recuperação de 191 s, pelos marcadores da falha | `analysis/fases.py` |
| Comparação pareada | contraste por bloco; teste exato por troca de sinal (12 blocos: menor p possível 2/2¹² ≈ 0,0005) | DT-021; capítulo 6, seção 6.7 |
| Regra de sucesso | interseção-união de redução de V, p99 não pior que +10 % e vazão útil não inferior a −10 % (IC t 95 %), mais rastreabilidade das ações | DT-021, DT-027 |
| Múltiplos testes | Holm m = 2 entre os efeitos do controlador (A4) e da regra A1 | DT-027 |
| *Bootstrap* | IC por blocos com a semente 20261108, como sensibilidade pré-registrada | ENTREGA, item 5 |
| Energia e CPU | CPU-s e energia por mil ações úteis, razão entre braços em log | `analysis/energia_proxy.py`; capítulo 6, seção 6.8 |
| Recuperação e convergência | Δ_rec (fim da falha até a recuperação) e Δ_conv (fim da carga até três rodadas seguidas sem divergência), divergência persistente se não converge até 600 s | capítulo 6, seção 6.7; Metodologia |

**Exclusão por *steal*.** O bloco sai dos desfechos de CPU e energia quando alguma execução dele tem *steal* acima de
5 % (`steal>5%`) ou não tem medida de *steal* (`steal-indisponivel`); os demais desfechos não mudam. Na análise oficial
8 dos 12 blocos da F2 saíram por `steal-indisponivel`, porque a primeira amostra do coletor chegou de 0,01 a 0,13 s
depois da primeira operação; o *steal* real foi zero em todas as execuções (validação, seção 4).

**Holm dos secundários.** A família pré-registrada tem 9 secundários por efeito (Δ_rec, Δ_conv, divergência
persistente, taxa de erro, falhas percebidas, CPU, energia com ociosidade 0,3, perda permanente e exposição). O
`comparar_bracos.py` pôs 11 (com o p99 sem espera e o p99 do Validate), um desvio conservador (D13). Os valores com a
família de 9, recalculados dos p-valores oficiais, estão na seção 4b da validação; nenhuma conclusão muda.

## 5. O que comparar

Valores de referência, todos em `docs/relatorio-tecnico-final/05-resultados.md`:

- **Regra de sucesso (seção 5.3):** controlador ativo (A4) com Δ violações −0,189 por mil ações [−0,268; −0,109],
  p = 0,0005; razão do p99 0,972; vazão útil 0,982; p de interseção-união 0,0012; **Holm 0,0025, melhoria**. Regra A1:
  Δ +0,019, p = 0,717; p de interseção-união 1,0; sem melhoria.
- **Por braço (12 blocos):** V por mil ações PO 0,378, PL 0,167, AO 0,374, AL 0,208; perda permanente 11, 9, 0 e 0
  sessões (validação, seção 2).
- **Secundários (seção 5.4), custo (5.6), energia (5.7), células descritivas (5.8):** nas células F1, F3, F4 e sem
  falha, zero pares de violação nos dois braços e nenhuma ação do controlador.
- **Sensibilidades (5.9).**

Com dados novos os números serão outros; o que se espera repetir é a direção e a decisão da regra de sucesso. Com os
brutos oficiais, a reexecução dá os quatro arquivos idênticos byte a byte (validação, seção 3).

## 6. Validação independente e complementos

Os *scripts* de `docs/validacao-analise-oficial-2026-11-11/` recalculam tudo sem importar o código do projeto:

```bash
python -I $V/valida_fatorial.py $T ~/analise/comparacao-principal.json ~/analise/comparacao-semfalha.json ~/analise/recalculo.json
python -I $V/compara.py ~/analise/recalculo.json ~/analise/comparacao-principal.json ~/analise/comparacao-semfalha.json
python -I $V/steal.py $T                                                    # por que o steal ficou sem medida
python -I $V/sens_energia.py $T ~/analise/comparacao-principal.json         # CPU e energia com os 12 blocos
python -E -P $V/complementos.py $T ~/analise/comparacao-principal.json ~/analise/comparacao-semfalha.json
python -E -P ~/tcc/docs/relatorio-tecnico-final/scripts/trilhas_controlador.py $T   # comportamento do controlador
```

- `sens_energia.py` é a análise complementar com os 12 blocos, **não pré-registrada**: com ela, o custo energético do
  controlador fica em no máximo cerca de +5 % (limite superior 1,047), contra o oficial de 4 blocos. Saída oficial em
  `sens-energia-saida.txt`.
- `complementos.py` dá a sensibilidade sem o bloco 13, o p99 só das ações bem-sucedidas, V sem a sonda de *replay* e
  as contagens por invariante e origem. Ele grava um `_lixo.json` na própria pasta; rode-o de uma cópia da pasta se não
  quiser alterar o clone.
- Saídas de referência versionadas: `compara-saida.txt`, `complementos-saida.txt`, `recalculo.json`,
  `sens-energia-saida.txt` e `docs/relatorio-tecnico-final/scripts/trilhas_controlador-saida.txt`.
