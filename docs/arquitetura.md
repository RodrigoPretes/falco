# Arquitetura do Falco

```mermaid
flowchart LR
    subgraph DEV["Máquina do dev da squad"]
        CLI["falco (CLI)<br/>solution → ambiente → recurso"]
        JSON["JSON do recurso<br/>solutions/sol/env/tipo/nome.json"]
        SOPS["sops encrypt<br/>chave da squad"]
        CLI --> JSON --> SOPS
    end

    subgraph SQ["GitHub · RodrigoPretes/squad-&lt;nome&gt; (privado)"]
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
        MI["id-falco-&lt;squad&gt;-&lt;env&gt;<br/>OIDC preso ao job_workflow_ref"]
        RG["rg-sol-env<br/>Key Vault, ..."]
        ST["tfstate HML / PRD<br/>(contém segredos)"]
        KV["kv-falco-keys<br/>chave SOPS por squad"]
    end

    AH --> MI
    AP --> MI
    P --> MI
    MI --> RG
    MI -.-> ST
    RUN -.descriptografa.-> KV
```

## Responsabilidades

| Peça | Onde mora | Dono |
|---|---|---|
| Módulos, stacks, schemas, policies, runner, workflow reutilizável | `RodrigoPretes/falco` | Plataforma |
| Identidades por squad/ambiente, aprovadores de PRD | Azure (`rg-falco-core`) + `config/squads/` no Falco | Plataforma + Segurança |
| Declaração dos recursos (JSON) | `RodrigoPretes/squad-<nome>` | Squad |
| Chaves de criptografia | `kv-falco-keys`, uma chave por squad | Plataforma (acesso por squad) |

## State

Um state por arquivo JSON:
`<squad>/<solution>/<ambiente>/<tipo>/<nome>.tfstate`, em storages separados para HML e PRD.
