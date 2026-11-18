# falco CLI

A CLI é a porta de entrada das superintendências. Ela **não** roda Terraform e **não** cria nada no Azure:
só gera e valida arquivos no repositório da superintendência seguindo as convenções do Falco.
A única chamada externa é a do `sops` no `falco encrypt`/`falco edit` (usa a chave no `kv-falco-keys`).

Código: `cli/` (Go). Os schemas, as superintendências e o template de repositório são embutidos no binário
(`assets.go`), então **a versão da CLI é a tag do Falco** — use a mesma versão do `@vX.Y.Z` do workflow do repo
(a CLI avisa se for diferente).

## Instalação

```bash
gh release download -R RodrigoPretes/falco -p 'falco_linux_amd64.tar.gz'   # sem tag = última release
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
? Região               eastus2 (padrão hml) | brazilsouth (padrão prd) | eastus | centralus | southcentralus | westus2 | westus3
? Tipo de recurso      keyvault — Key Vault | solution — só o resource group
? Nome do Key Vault    kv-credito-pix-hml        (sugestão pela convenção, validada pelo schema)
? Criar os arquivos?   Sim

✔ criado pix/hml/solution/pix.json                      (resource group rg-credito-pix-hml em brazilsouth)
✔ criado pix/hml/keyvault/kv-credito-pix-hml.json       (região eastus2)
✔ criado pix/hml/keyvault/kv-credito-pix-hml.secrets.json   (variáveis em texto puro — NÃO vai para o Git)

Próximos passos:
  1. Escreva as variáveis em pix/hml/keyvault/kv-credito-pix-hml.secrets.json ("NOME": "valor real")
  2. falco encrypt --credito pix/hml/keyvault/kv-credito-pix-hml.json
  3. falco validate
  4. git checkout -b feat/... && git add . && git commit && git push
  5. Abra o PR para a main
```

- **Região**: padrão `eastus2` em HML e `brazilsouth` em PRD (`config/regions.json`); vale para os recursos.
  O **resource group fica sempre em `brazilsouth`** (o schema da solution só aceita essa região).
- **Perguntas**: só os campos obrigatórios do tipo (e os marcados `x-falco-ask`). Os opcionais vão para o JSON com o
  padrão do schema (ex.: `sku_name`, `public_network_access_enabled`) e podem ser editados no arquivo.
- **Segredos nunca no terminal**: tipos com `x-falco-kind: secrets` (Key Vault) ganham o `<recurso>.secrets.json`:

```json
{
  "_leia-me": [ "...explica o que fazer, o comando de encrypt e que o arquivo é apagado..." ],
  "NOME-DA-VARIAVEL": "valor real"
}
```
  Troque o exemplo pelas variáveis (`"DB-PASSWORD": "..."`, uma por linha). O `falco encrypt --<sup>` valida, grava os
  valores **criptografados** em `parameters.secrets` do JSON do recurso e **apaga** o `.secrets.json`. O arquivo é a lista
  completa: variável que sair dele é removida do cofre no próximo apply (aparece no plan). Para alterar depois:
  `falco secrets --<sup> <recurso>.json` recria o arquivo com os valores atuais (descriptografa), edite e rode o `encrypt`.
  O `.secrets.json` está no `.gitignore` do repo; se for commitado mesmo assim, a pipeline reprova o PR.

A superintendência vem do nome do repositório (remote `origin`); `--superintendencia` sobrescreve.
`FALCO_ACCESSIBLE=1` usa prompts em texto puro (também é o modo automático quando o stdin não é um terminal).

## Comandos

| Comando | O que faz |
|---|---|
| `falco` / `falco new` | Modo interativo (acima). |
| `falco new <tipo> --solution <s> --env <hml\|prd> [--region <r>] [--name <n>] [--set k=v]...` | Mesmo, sem perguntas. `--set secrets=DB-PASSWORD,API-KEY` só semeia os nomes no `.secrets.json`. |
| `falco encrypt --<sup> <arquivo>...` | Lê o `<recurso>.secrets.json`, injeta e criptografa em `parameters.secrets` (chave da superintendência: `--credito`, `--financeiro`, `--estrategia`) e apaga o arquivo. Aceita o JSON do recurso ou o `.secrets.json`. Se o sops falhar, o JSON volta ao que era e o `.secrets.json` fica. Recusa chave de outra superintendência. |
| `falco secrets --<sup> <arquivo>` | Recria o `<recurso>.secrets.json` com as variáveis atuais (sops decrypt) para editar. |
| `falco edit [--<sup>] <arquivo>` | `sops edit` de um arquivo já criptografado (para variáveis, prefira `secrets` + `encrypt`). |
| `falco validate [arquivo...]` | Mesmas regras do `falco-run.sh validate` + chave de outra superintendência; avisa `.secrets.json` pendentes. Sem argumentos valida o repositório todo. |
| `falco init [sup]` | Cria `.github/workflows/falco.yml`, `.sops.yaml`, `.gitignore` e `README.md` (`templates/superintendencia/`). |
| `falco version` | Versão da CLI, superintendências conhecidas e versão do Falco usada pelo repositório. |

## Perguntas por tipo (vêm do schema)

A fonte da verdade são os `schemas/<tipo>.schema.json`: um tipo novo aparece na CLI sem mudar código.

| No schema | Na CLI |
|---|---|
| `required` | perguntado (os opcionais só com `x-falco-ask: true`) |
| `default` / `const` | valor gravado no JSON quando não perguntado; sugestão quando perguntado |
| `enum` | seleção, com o padrão primeiro |
| `type: boolean` | Sim/Não |
| `type: string` + `pattern` | texto validado pelo pattern |
| `description` | texto de ajuda da pergunta |
| `x-falco-prompt` | texto da pergunta (português) |
| `x-falco-suggest` | sugestão de valor, ex.: `kv-{superintendencia}-{solution}-{environment}` (encurtada até casar com o pattern) |
| `x-falco-kind: region` | preenchido pelo passo "Região" (o `enum` precisa bater com `config/regions.json` — teste da CLI confere) |
| `x-falco-kind: secrets` | nunca perguntado: vira o `<recurso>.secrets.json` |
| `x-falco-kind: subnet` + `x-falco-subnet-purpose` | lista as subnets de `config/networks.json` do ambiente, do propósito e da região escolhida |
| `x-falco-kind: domain` | lista os domínios de `config/domains.json` do ambiente |
| `x-falco-kind: ref` + `x-falco-ref` / `x-falco-ref-from` | lista os recursos daquele tipo já declarados na solution/ambiente |
| `x-falco-kind: role` | lista as roles de `config/roles.json` permitidas no escopo escolhido |
| `x-falco-when` | só pergunta se outros campos tiverem os valores indicados |
| `x-falco-ref-same-location` | o recurso referenciado precisa estar na mesma região (validado antes de gravar) |
| `type: array` de objetos | não perguntado: grava o `default` e o dev edita o JSON |

Referência completa (e como criar um tipo): [`docs/novo-tipo-de-recurso.md`](../docs/novo-tipo-de-recurso.md).

`solution`, `environment`, a região e `name` são preenchidos pelo contexto (pasta, ambiente, região e nome escolhidos).

## Desenvolvimento

```bash
go test ./... && go vet ./...
go run ./cli/cmd/falco --help
go build -ldflags "-X github.com/RodrigoPretes/falco/cli/internal/commands.Version=v0.2.0" -o falco ./cli/cmd/falco
```
Release: `scripts/release.sh vX.Y.Z` cria a tag; `.github/workflows/cli-release.yml` (GoReleaser) publica
os binários (linux/darwin/windows, amd64/arm64) na Release.
