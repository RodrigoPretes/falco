# falco CLI

A CLI é a porta de entrada das superintendências. Ela **não** roda Terraform e **não** cria nada no Azure:
só gera e valida arquivos no repositório da superintendência seguindo as convenções do Falco.
A única chamada externa é a do `sops` no `falco encrypt`/`falco edit` (usa a chave no `kv-falco-keys`).

Código: `cli/` (Go). Os schemas, as superintendências e o template de repositório são embutidos no binário
(`assets.go`), então **a versão da CLI é a tag do Falco** — use a mesma versão do `@vX.Y.Z` do workflow do repo
(a CLI avisa se for diferente).

## Instalação

```bash
gh release download v0.2.0 -R RodrigoPretes/falco -p 'falco_linux_amd64.tar.gz'
tar xzf falco_linux_amd64.tar.gz falco && sudo mv falco /usr/local/bin/
```
Também precisa de: `sops` (https://github.com/getsops/sops/releases), `az login` e estar no grupo
`grp-falco-<superintendencia>-devs` (dá acesso à chave de criptografia).

## Fluxo interativo

Dentro do clone do repositório da superintendência (ex.: `credito`):

```
$ falco
Falco · superintendência Crédito

? Solution             emprestimos | + nova solution
? Ambiente             Homologação (hml) | Produção (prd)
? Tipo de recurso      keyvault — Key Vault | solution — só o resource group
? Nome do Key Vault    kv-credito-emprestim-hml        (sugestão pela convenção, validada pelo schema)
? Região do Azure      brazilsouth
? SKU                  standard (padrão) | premium
? Acesso público?      Sim
? Variáveis de ambiente (segredos)   DB-PASSWORD, API-KEY
? Object IDs que vão LER os segredos (opcional)
? Tags extras (opcional)
? Criar os arquivos?   Sim

✔ criado emprestimos/hml/solution/emprestimos.json      (só se a solution ainda não existir no ambiente)
✔ criado emprestimos/hml/keyvault/kv-credito-emprestim-hml.json

Próximos passos:
  1. Preencha os valores de API-KEY, DB-PASSWORD em ... (onde está PREENCHA)
  2. falco encrypt --credito emprestimos/hml/keyvault/kv-credito-emprestim-hml.json
  3. falco validate
  4. git checkout -b feat/... && git add . && git commit && git push
  5. Abra o PR para a main
```

A superintendência vem do nome do repositório (remote `origin`); `--superintendencia` sobrescreve.
`FALCO_ACCESSIBLE=1` usa prompts em texto puro (também é o modo automático quando o stdin não é um terminal).

## Comandos

| Comando | O que faz |
|---|---|
| `falco` / `falco new` | Modo interativo (acima). |
| `falco new <tipo> --solution <s> --env <hml\|prd> [--name <n>] [--set k=v]...` | Mesmo, sem perguntas. Ex.: `--set secrets=DB-PASSWORD,API-KEY --set sku_name=premium --set tags.time=pix`. |
| `falco encrypt --<sup> <arquivo>...` | Criptografa só `parameters.secrets` com a chave da superintendência (`--credito`, `--financeiro`, `--estrategia`). Recusa se houver `PREENCHA`, se o arquivo já estiver criptografado ou se a chave não for a do repositório (a pipeline não conseguiria descriptografar). |
| `falco edit [--<sup>] <arquivo>` | `sops edit` de um arquivo já criptografado (editar na mão quebra o MAC). |
| `falco validate [arquivo...]` | Mesmas regras do `falco-run.sh validate` + placeholder não preenchido + chave de outra superintendência. Sem argumentos valida o repositório todo. |
| `falco init [sup]` | Cria `.github/workflows/falco.yml`, `.sops.yaml` e `README.md` do repositório da superintendência (`templates/superintendencia/`). |
| `falco version` | Versão da CLI, superintendências conhecidas e versão do Falco usada pelo repositório. |

## Perguntas por tipo (vêm do schema)

A fonte da verdade são os `schemas/<tipo>.schema.json`: um tipo novo aparece na CLI sem mudar código.

| No schema | Na CLI |
|---|---|
| `required` | obrigatório (os demais aparecem como "(opcional)") |
| `enum` | seleção; `default` marcado como "(padrão)" |
| `type: boolean` | Sim/Não com o `default` |
| `type: string` + `pattern` | texto validado pelo pattern |
| `type: array` (strings) | lista separada por vírgula |
| `type: object` (strings) | `chave=valor, chave=valor` |
| `description` | texto de ajuda da pergunta |
| `x-falco-prompt` | texto da pergunta (português) |
| `x-falco-suggest` | sugestão de valor, ex.: `kv-{superintendencia}-{solution}-{environment}` (encurtada até casar com o pattern) |
| `x-falco-kind: secrets` | pergunta só os **nomes** das variáveis; os valores ficam `PREENCHA` para o dev preencher antes do `falco encrypt` |

`solution`, `environment` e `name` são preenchidos pelo contexto (pasta, ambiente e nome escolhidos).

## Desenvolvimento

```bash
go test ./... && go vet ./...
go run ./cli/cmd/falco --help
go build -ldflags "-X github.com/RodrigoPretes/falco/cli/internal/commands.Version=v0.2.0" -o falco ./cli/cmd/falco
```
Release: `scripts/release.sh vX.Y.Z` cria a tag; `.github/workflows/cli-release.yml` (GoReleaser) publica
os binários (linux/darwin/windows, amd64/arm64) na Release.
