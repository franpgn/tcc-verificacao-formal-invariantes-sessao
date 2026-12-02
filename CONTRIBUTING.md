# Contribuindo

Convenções de ramos, *commits* e *pull requests* deste repositório.

## Padrão de *branches*

```
main                          # linha de entrega; só recebe merge após validação do autor
feature/<descrição-curta>     # nova funcionalidade
fix/<descrição-curta>         # correção de bug
docs/<descrição-curta>        # somente documentação
refactor/<descrição-curta>    # reorganização sem mudança de comportamento
test/<descrição-curta>        # adição ou ajuste de testes
```

## Padrão de commits

Mensagens curtas em modo imperativo, com prefixo de tipo:

```
feat: <descrição>
fix: <descrição>
docs: <descrição>
test: <descrição>
refactor: <descrição>
chore: <descrição>
```

Exemplos:

```
feat: adiciona configuração DIST_ASYNC para o cache sessions
fix: corrige timeout do health check do nó isn3
docs: registra decisão D-005 sobre versionamento de runs
test: adiciona smoke test do workload contra cluster local
```

## Padrão de pull request

Todo PR traz as seções:

- Objetivo
- Alterações realizadas
- Como testar
- Evidências
