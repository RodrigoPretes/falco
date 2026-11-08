# falco CLI — especificação (ainda não implementada)

A CLI é a porta de entrada das squads. Ela **não** roda Terraform e **não** fala com o Azure:
só gera arquivos no repositório da squad seguindo as convenções do Falco.

## Fluxo interativo

```
$ falco
? Solution:        pagamentos            (lista as pastas em solutions/ + "nova solution")
? Ambiente:        hml | prd
? Recurso:         keyvault              (lista os tipos com schema em schemas/)
? Nome:            kv-pagamentos-hml     (sugestão pela convenção; valida pelo pattern do schema)

✔ criado solutions/pagamentos/hml/solution/pagamentos.json   (só se a solution for nova)
✔ criado solutions/pagamentos/hml/keyvault/kv-pagamentos-hml.json

Próximos passos:
  1. Preencha os valores em "secrets" (nomes só com letras, números e hífen)
  2. sops encrypt -i solutions/pagamentos/hml/keyvault/kv-pagamentos-hml.json
  3. git checkout -b feat/kv-pagamentos-hml && git add . && git commit && git push
  4. Abra o PR para a main
```

Também deve aceitar modo não interativo:
`falco new keyvault --solution pagamentos --env hml --name kv-pagamentos-hml`

## Comandos

| Comando | O que faz |
|---|---|
| `falco` / `falco new` | Gera o(s) JSON(s) do recurso a partir do schema (campos obrigatórios + defaults). |
| `falco validate` | Roda localmente a mesma validação da pipeline (`scripts/falco-run.sh validate`). |
| `falco encrypt <arquivo>` | Atalho para `sops encrypt -i` usando o `.sops.yaml` da squad. |
| `falco edit <arquivo>` | Atalho para `sops edit` (editar arquivo criptografado sem quebrar o MAC). |
| `falco init` | Cria a estrutura de um repositório de squad novo (`.github/workflows/falco.yml`, `.sops.yaml`, `solutions/`). |

## Regras

- A fonte da verdade dos campos são os arquivos `schemas/<tipo>.schema.json` deste repositório.
  A CLI lê os schemas; adicionar um tipo novo no Falco já aparece na CLI sem mudar código.
- A CLI sempre trabalha com a versão (tag) do Falco que o repositório da squad referencia no
  `.github/workflows/falco.yml`, para não gerar JSON que a pipeline daquela squad ainda não entende.
- Nunca grava segredo em texto puro fora do arquivo que vai ser criptografado.

## Em aberto

- Linguagem da CLI (Go, Python, Node ou PHP).
- Distribuição: binário único em GitHub Releases, ou pacote instalado via gerenciador.
