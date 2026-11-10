# Renderiza as mensagens do Falco no PR (Markdown). Usado por scripts/gh/report.sh.
# Entrada: {mode, results[], ctx, pr, sha, author, commenter, envs[], approvers[], gate, merge, run_url, mascot}
#   results[]: linhas do falco-run.sh (+ phase: validate|plan|apply)
#   ctx (plan):  toJSON(needs) do workflow → {validate: {result}, plan: {result}}
#   ctx (apply): {gate, validate, hml, prd, merge} com o outcome de cada step

def envname: if . == "hml" then "HML" elif . == "prd" then "PRD" else . end;
def n($k): (.[$k] // 0);
def counts:
  [ (if n("add") > 0 then "+\(n("add")) criar" else empty end),
    (if n("change") > 0 then "~\(n("change")) alterar" else empty end),
    (if n("replace") > 0 then "±\(n("replace")) recriar" else empty end),
    (if n("destroy") > 0 then "−\(n("destroy")) destruir" else empty end) ]
  | if length == 0 then "sem mudanças" else join(" · ") end;
def resultcell:
  if .status == "changes" then "🟢 " + counts
  elif .status == "no-changes" then "⚪ sem mudanças"
  elif .status == "applied" then "✅ aplicado: " + counts
  elif .status == "error" then "❌ erro (detalhes abaixo)"
  elif .status == "ok" then "✔️ válido"
  else .status end;
def code: "```\n" + (. | rtrimstr("\n")) + "\n```";
def ats: map("@" + .) | join(" ");

. as $r
| ($r.results | map(select(.status == "error"))) as $errors
| ($r.results | map(select(.phase == "plan" and .status != "error"))) as $planned
| ($planned | map(select(.status == "changes"))) as $changes

# ---------------------------------------------------------------- blocos
| def header($title; $subtitle):
    "<!-- falco-\($r.mode) -->\n"
    + "<img src=\"\($r.mascot)\" alt=\"Falco\" width=\"64\" height=\"64\" align=\"left\">\n\n"
    + "### \($title)\n\($subtitle)\n<br clear=\"left\">\n";
  def footer:
    "\n---\n<sub>" + (if ($r.sha // "") != "" then "commit `\($r.sha[0:7])` · " else "" end)
    + "[execução](\($r.run_url)) · 🦅 Falco</sub>\n";
  def table($rows):
    if ($rows | length) == 0 then ""
    else "\n| Ambiente | Arquivo | Resultado |\n|---|---|---|\n"
      + ($rows | sort_by(.env, .file) | map("| \(.env | envname) | `\(.file)` | \(resultcell) |") | join("\n")) + "\n"
    end;
  def errors_md:
    if ($errors | length) == 0 then ""
    else "\n#### O que corrigir\n"
      + ($errors | to_entries | map(
          "\n**\(.key + 1).** `\(.value.file)`" + (if (.value.env // "") != "" then " · \(.value.env | envname)" else "" end)
          + "\n\(.value.error)\n"
          + (if (.value.detail // "") != "" then "\n" + (.value.detail | code) + "\n" else "" end)
        ) | join(""))
    end;
  def destroy_md($rows):
    ($rows | map(select(n("destroy") > 0 or n("replace") > 0))) as $d
    | if ($d | length) == 0 then ""
      else "\n> [!WARNING]\n> **Este plan destrói ou recria recursos.** Confira antes de aplicar:\n"
        + ($d | map("> - \(.env | envname) `\(.file)`: " + ((.destroyed // []) | map("`\(.)`") | join(", "))) | join("\n")) + "\n"
      end;
  def warnings_md:
    ($changes | map(select((.warnings // []) | length > 0))) as $w
    | if ($w | length) == 0 then ""
      else "\n<details><summary>🛡️ Avisos de política (Checkov) — não bloqueiam por enquanto</summary>\n\n"
        + ($w | map("- \(.env | envname) `\(.file)`\n" + (.warnings | map("  - \(.)") | join("\n"))) | join("\n"))
        + "\n</details>\n"
      end;
  # Plan completo de cada arquivo, enquanto couber no comentário (limite do GitHub: 65536 caracteres).
  def details($base; $rows):
    reduce ($rows | map(select((.plan // "") != "")) | sort_by(.env, .file))[] as $x (
      {text: "", cut: false};
      ("\n<details><summary>Plan completo · \($x.env | envname) · <code>\($x.file)</code></summary>\n\n"
        + ($x.plan | code) + "\n</details>\n") as $d
      | if ($base + .text + $d | length) < 60000 then .text += $d else .cut = true end)
    | .text + (if .cut then "\n_Plan completo grande demais para o comentário: veja a execução._\n" else "" end);

# ---------------------------------------------------------------- plan
  def plan_msg:
    ($r.ctx.validate.result // "") as $vr | ($r.ctx.plan.result // "") as $pr
    | (($vr == "failure" or $vr == "cancelled" or $pr == "failure" or $pr == "cancelled") and ($errors | length) == 0) as $infra
    | ($changes | map(select(.env == "prd")) | length > 0) as $prd
    | (($r.approvers | length) > 0 and $prd and (($r.approvers | index($r.author)) == null)) as $needs_approval
    | if ($errors | length) > 0 or $infra then
        header("Falco · precisa de ajuste ❌";
          "@\($r.author), o plan não passou. Corrija os itens abaixo e faça push no mesmo branch: o Falco roda de novo e atualiza esta mensagem.")
        + errors_md
        + (if $infra then "\n#### Falha fora do Terraform\nUm job do Falco falhou antes de chegar no Terraform (login no Azure, instalação de ferramentas ou instabilidade do GitHub). Abra a [execução](\($r.run_url)); se for instabilidade, use *Re-run failed jobs*.\n" else "" end)
        + (if ($planned | length) > 0 then "\n#### O que passou\n" + table($planned) else "" end)
      elif ($changes | length) == 0 then
        header("Falco · nada muda na infraestrutura ℹ️";
          "@\($r.author), o plan não encontrou mudanças para aplicar.")
        + table($planned)
        + "\n**Próximo passo:** comente `falco apply` para só fazer o merge.\n"
      else
        (if $needs_approval
          then header("Falco · plan ok, falta aprovação de PRD ⏳";
                 "@\($r.author), o plan deu certo e não há nada para corrigir. Como o PR altera **PRD**, falta a aprovação.")
          else header("Falco · plan pronto para aplicar ✅";
                 "@\($r.author), o plan deu certo e não há nada para corrigir.") end)
        + table($planned)
        + destroy_md($changes)
        + warnings_md
        + "\n#### Próximo passo\n"
        + (if $needs_approval
            then "1. Um aprovador de PRD aprova o PR (*Review changes → Approve*): \($r.approvers | ats).\n2. Você comenta `falco apply`.\n"
            else "Comente `falco apply` neste PR.\n" end)
        + "\nO Falco aplica em " + ($changes | map(.env) | unique | map(envname) | join(" e depois em "))
        + " e, se tudo der certo, faz o merge sozinho. Se você fizer push de novo, o plan roda outra vez e esta mensagem é atualizada.\n"
      end
    | . as $base | $base + details($base; $planned) + footer;

# ---------------------------------------------------------------- apply
  def outcome($e): ($r.ctx[$e] // "skipped");
  def env_lines:
    "\n" + ($r.envs | map(. as $e | outcome($e) as $o
      | (if $o == "success" then "✅" elif $o == "failure" then "❌" elif $o == "cancelled" then "⚠️" else "⏭️" end)
        + " **\($e | envname)** · "
        + (if $o == "success" then "aplicado" elif $o == "failure" then "falhou"
           elif $o == "cancelled" then "cancelado" else "não executado" end)) | join("  \n")) + "\n";
  def applied_table: table($r.results | map(select(.phase == "apply" and .status != "error")));
  def apply_msg:
    ($r.envs | map(outcome(.)) + [outcome("validate")]) as $os
    | if outcome("gate") == "failure" then
        header("Falco apply recusado ⛔"; "@\($r.commenter), nada foi aplicado.")
        + "\n" + (if ($r.gate // "") != "" then $r.gate
                  else "As checagens falharam por um erro inesperado. Veja a [execução](\($r.run_url)) e comente `falco apply` de novo." end) + "\n"
      elif ($os | index("failure")) != null then
        header("Falco apply falhou ❌"; "@\($r.author), o PR continua aberto e **não** foi mergeado.")
        + env_lines + applied_table + errors_md
        + "\n#### Próximo passo\nCorrija no branch (push) e, com o plan verde, comente `falco apply` de novo. O que já foi aplicado vai aparecer como *sem mudanças*. Não corrija pelo portal do Azure.\n"
      elif ($os | index("cancelled")) != null or outcome("gate") == "cancelled" or outcome("merge") == "cancelled" then
        header("Falco apply cancelado ⚠️"; "@\($r.author), a execução foi cancelada e o PR **não** foi mergeado.")
        + env_lines + applied_table
        + "\nComente `falco apply` de novo para continuar (o que já foi aplicado vai aparecer como *sem mudanças*).\n"
      elif outcome("merge") != "success" then
        header("Falco aplicou, mas o merge falhou ⚠️";
          "@\($r.author), a infraestrutura **já está** com a mudança, mas o PR não foi mergeado.")
        + env_lines + applied_table
        + (if ($r.merge.error // "") != "" then "\n" + ($r.merge.error | code) + "\n" else "" end)
        + "\n#### Próximo passo\nFaça o merge pelo botão do PR. A pipeline da `main` vai planejar de novo e não deve encontrar mudanças"
        + (if ($r.envs | index("prd")) != null then " (ela também abre a issue de aprovação de PRD: aprove para concluir)" else "" end) + ".\n"
      else
        header("Falco apply concluído ✅";
          "@\($r.author), aplicado em " + ($r.envs | map(envname) | join(" e ")) + " e PR mergeado.")
        + env_lines + applied_table
        + "\nMerge: `\(($r.merge.sha // "")[0:7])`"
        + (if $r.merge.branch_deleted then " · branch `\($r.merge.branch)` apagado" else "" end) + ".\n"
      end
    | . + footer;

  def start_msg:
    header("Falco apply em andamento 🦅";
      "@\($r.author), aplicando em " + ($r.envs | map(envname) | join(" → ")) + " o commit `\($r.sha[0:7])`.")
    + "\nAcompanhe na [execução](\($r.run_url)). Ao terminar, o Falco comenta o resultado aqui e, se tudo der certo, faz o merge.\n";

  if $r.mode == "plan" then plan_msg
  elif $r.mode == "apply" then apply_msg
  else start_msg end
