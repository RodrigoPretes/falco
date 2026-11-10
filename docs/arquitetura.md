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
        P["plan HML / PRD + Checkov<br/>resumo comentado no PR"]
        V --> P
    end

    subgraph MAIN["No merge na main"]
        RQ["exige PR mergeado"]
        AH["apply HML"]
        G["issue de aprovação<br/>(aprovadores em config/)"]
        AP["apply PRD"]
        RQ --> AH
        RQ --> G --> AP
    end

    RUN --> PR
    RUN --> MAIN

    subgraph AZ["Azure"]
        PL["id-falco-platform-&lt;env&gt;<br/>só cria RG + dá permissão nele"]
        MI["id-falco-&lt;sup&gt;-&lt;env&gt;<br/>Reader na subscription<br/>Contributor só nos RGs dela"]
        RG["rg-&lt;sup&gt;-&lt;solution&gt;-&lt;env&gt;<br/>Key Vault, ..."]
        ST["tfstate HML / PRD<br/>(contém segredos)"]
        KV["kv-falco-keys<br/>uma chave por superintendência"]
    end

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
- O stack `solution` dá à identidade da superintendência *Contributor* e *RBAC Administrator* (condicionado às roles
  de segredo do Key Vault) **só no RG da solution**. O nome do RG leva a superintendência (vem do nome do repo,
  não do JSON), então Crédito não consegue apontar para um RG de Financeiro.
- State: cada identidade só lê/grava blobs sob `<sup>/` (ABAC). Chave SOPS: cada identidade e cada grupo de devs só
  usa a própria chave.
- Risco residual aceito: a identidade de plataforma poderia atribuir *Contributor* em qualquer escopo às identidades
  das superintendências; ela só é usada pelo código do Falco na tag (credencial federada presa ao `job_workflow_ref`).

## State

Um state por arquivo JSON, em storages separados para HML e PRD (contêm os segredos em texto puro: tratados como sensíveis).
