# Arquitetura do Falco

```mermaid
flowchart LR
    subgraph DEV["Máquina do dev da superintendência"]
        CLI["falco (CLI)<br/>solution → ambiente → região → recurso"]
        JSON["JSON do recurso<br/>solution/env/tipo/nome.json"]
        SEC["recurso.secrets.json<br/>(texto puro, fora do Git)"]
        SOPS["falco encrypt --&lt;sup&gt;<br/>chave da superintendência"]
        CLI --> JSON
        CLI --> SEC --> SOPS
        JSON --> SOPS
    end

    subgraph SQ["GitHub · RodrigoPretes/&lt;sup&gt; (privado)<br/>financeiro · credito · estrategia"]
        REPO["branch → PR para main"]
        PIPE[".github/workflows/falco.yml<br/>uses: falco.yml@vX.Y.Z"]
    end

    subgraph FP["GitHub · RodrigoPretes/falco (privado)"]
        WF["workflow reutilizável<br/>+ action interna"]
        RUN["scripts/falco-run.sh"]
        STK["stacks/ + modules/<br/>schemas/ + config/"]
    end

    SOPS --> REPO
    REPO --> PIPE
    PIPE -.uses.-> WF
    WF --> RUN
    RUN --> STK

    subgraph PR["No PR"]
        V["validar: schema, caminho,<br/>segredos criptografados"]
        P["plan HML / PRD + Checkov"]
        M["mensagem única no PR<br/>(mascote, o que corrigir, próximo passo)"]
        V --> P --> M
    end

    subgraph FA["Comentário 'falco apply' (autor do PR)"]
        GT["checagens: autor, em dia com a main,<br/>plan verde, aprovação de PRD"]
        AA["apply HML → apply PRD"]
        MG["merge do PR + mensagem"]
        GT --> AA --> MG
    end

    subgraph MAIN["Merge manual na main (fallback)"]
        RQ["exige PR mergeado"]
        AH["apply HML"]
        G["issue de aprovação<br/>(aprovadores em config/)"]
        AP["apply PRD"]
        RQ --> AH
        RQ --> G --> AP
    end

    RUN --> PR
    RUN --> FA
    RUN --> MAIN

    subgraph AZ["Azure"]
        PL["id-falco-platform-&lt;env&gt;<br/>só cria RG + dá permissão nele"]
        MI["id-falco-&lt;sup&gt;-&lt;env&gt;<br/>Reader na subscription<br/>Contributor só nos RGs dela"]
        RG["rg-&lt;sup&gt;-&lt;solution&gt;-&lt;env&gt;<br/>Key Vault, ..."]
        ST["tfstate HML / PRD<br/>(contém segredos)"]
        KV["kv-falco-keys<br/>uma chave por superintendência"]
    end

    AA --> PL
    AA --> MI
    AH --> PL
    AP --> PL
    AH --> MI
    AP --> MI
    P --> MI
    PL -->|stack solution| RG
    MI -->|demais stacks| RG
    MI -.-> ST
    RUN -.descriptografa.-> KV
```

## Responsabilidades

| Peça | Onde mora | Dono |
|---|---|---|
| Módulos, stacks, schemas, policies, runner, workflow reutilizável, CLI | `RodrigoPretes/falco` | Plataforma |
| Identidades (plataforma e por superintendência/ambiente), aprovadores de PRD | Azure (`rg-falco-core`) + `config/` no Falco | Plataforma + Segurança |
| Declaração dos recursos (JSON) | `RodrigoPretes/<sup>` (`financeiro`, `credito`, `estrategia`) | Superintendência |
| Chaves de criptografia | `kv-falco-keys`, uma chave por superintendência; devs via `grp-falco-<sup>-devs` | Plataforma |

## Nomes

| Coisa | Convenção | Exemplo |
|---|---|---|
| Repositório | `<sup>` | `RodrigoPretes/credito` |
| JSON | `<solution>/<env>/<tipo>/<nome>.json` | `emprestimos/hml/keyvault/kv-credito-emprestim-hml.json` |
| Resource group | `rg-<sup>-<solution>-<env>`, sempre em `brazilsouth` | `rg-credito-emprestimos-hml` |
| Região dos recursos | escolhida na CLI; padrão `eastus2` (hml) / `brazilsouth` (prd) — `config/regions.json` | KV em `eastus2` dentro do RG brasileiro |
| Variáveis de um recurso | `<recurso>.secrets.json` (texto puro, `.gitignore`) → `falco encrypt` → `parameters.secrets` criptografado | `kv-credito-pix-hml.secrets.json` |
| Identidade da pipeline | `id-falco-<sup>-<env>` | `id-falco-credito-hml` |
| Chave SOPS | `<sup>` em `kv-falco-keys` | `credito` |
| Grupo de devs | `grp-falco-<sup>-devs` | `grp-falco-credito-devs` |
| State | `<sup>/<solution>/<env>/<tipo>/<nome>.tfstate` | `credito/emprestimos/hml/keyvault/kv-credito-emprestim-hml.tfstate` |

## Isolamento entre superintendências

- A identidade de uma superintendência **não tem escrita na subscription**: só *Reader* (para o plan).
- Quem cria o resource group de uma solution é a identidade de plataforma (`id-falco-platform-<env>`), no apply do
  stack `solution`, e ela só consegue: criar/ler resource groups (custom role *Falco Solution Creator*), atribuir
  *Contributor* e *RBAC Administrator* às identidades das superintendências (condição ABAC) e gravar states
  `*/*/<env>/solution/*.tfstate`. Credencial federada só na `main` dos repos das superintendências, no workflow do Falco na tag.
- O stack `solution` dá à identidade da superintendência *Contributor* e *RBAC Administrator* (condicionado à allowlist
  `config/roles.json`, usada pelos tipos `keyvault` e `roleassignment`) **só no RG da solution**. O nome do RG leva a superintendência (vem do nome do repo,
  não do JSON), então Crédito não consegue apontar para um RG de Financeiro.
- Rede: subnets e zonas privadas existentes do catálogo `config/networks.json` (`rg-falco-network-<env>`); a
  identidade da superintendência só tem *Falco Network Joiner* (join), nunca altera VNet/subnet.
- State: cada identidade só lê/grava blobs sob `<sup>/` (ABAC). Chave SOPS: cada identidade e cada grupo de devs só
  usa a própria chave.
- Risco residual aceito: a identidade de plataforma poderia atribuir *Contributor* em qualquer escopo às identidades
  das superintendências; ela só é usada pelo código do Falco na tag (credencial federada presa ao `job_workflow_ref`).

## `falco apply` (apply → merge)

Modelo do Atlantis: o que é aplicado é o PR, e o merge só acontece se o apply der certo. A `main` só recebe o que já
está na infraestrutura; se o apply falhar, o PR continua aberto e a correção é feita nele mesmo.

1. O autor do PR comenta `falco apply` (texto exato). O workflow da superintendência escuta `issue_comment`, que
   sempre roda com o workflow da `main` (o PR não altera o gatilho).
2. `scripts/gh/apply-gate.sh` confere, só pela API do GitHub e pelo config do Falco: autor do PR com escrita; PR
   aberto, sem draft, sem fork, sem conflito; **em dia com a `main`** (`behind_by == 0`, então o plan revisado é o que
   será aplicado); **plan verde no commit atual**; aprovação de PRD (provisório: *Approve* no commit atual de um
   aprovador de `approvers.prd`, ou o próprio aprovador comentando).
3. Checkout exatamente do commit checado → `falco-run.sh validate` → `apply hml` → `apply prd` (para na primeira
   falha; o apply roda o Checkov antes de aplicar). O "plan verde" do item 2 é só aviso cedo: no `pull_request` o
   GitHub roda o workflow que está no PR, então quem tem escrita poderia trocá-lo por um que sempre passa. Por isso
   a validação e o Checkov rodam de novo aqui com o código do Falco, e o gate recusa PR que mexe em `.github/`.
4. `scripts/gh/merge.sh`: merge preso ao commit aplicado (`sha`), apaga o branch.
5. `scripts/gh/report.sh apply`: comentário com o resultado (sempre, mesmo se algo falhou).

Detalhes:
- Um job só com `concurrency: falco-<repo>-apply` (a mesma dos applies de push): dois `falco apply` não rodam ao
  mesmo tempo, e o segundo é checado de novo depois que o primeiro mergeou (aí ele estará atrás da `main`).
- OIDC: no `issue_comment` o `sub` é `ref:refs/heads/main` + `job_workflow_ref` do Falco na tag → mesma credencial
  federada `main-<versão>`. Consequência: a credencial da `main` agora aplica código de PR ainda não mergeado, mas só
  pelo workflow do Falco e só depois das checagens acima.
- O merge feito com o `GITHUB_TOKEN` não dispara o workflow de push (regra do GitHub): não há apply duplicado.
- Merge manual continua funcionando como antes (fallback): apply HML depois do merge e issue de aprovação de PRD.

## Mensagens no PR

`falco-run.sh` grava um resultado por arquivo em JSON Lines (`$RUNNER_TEMP/falco-out/results-<fase>-<env>.jsonl`:
status, erro, detalhe do terraform/schema/Checkov, contagens do plan). No PR, os jobs de validate/plan sobem esses
arquivos como artefato (1 dia) e o job `mensagem no PR` publica **um comentário fixo** (atualizado a cada push) com
o mascote: plan pronto / falta aprovação de PRD / precisa de ajuste (lista do que corrigir) / nada muda, a tabela
por ambiente e arquivo, aviso de destroy/recriação, avisos do Checkov e o plan completo em `<details>`.
O mascote é `.github/falco.png` do próprio repo da superintendência (criado pelo `falco init`), porque quem vê o PR
não tem acesso ao repo do Falco. A renderização fica em `scripts/gh/report.jq`, testada por
`scripts/gh/report_test.sh` (`testdata/`, `UPDATE=1` regrava os esperados).

## State

Um state por arquivo JSON, em storages separados para HML e PRD (contêm os segredos em texto puro: tratados como sensíveis).
