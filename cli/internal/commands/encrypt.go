package commands

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/spf13/cobra"

	"github.com/RodrigoPretes/falco/cli/internal/catalog"
	"github.com/RodrigoPretes/falco/cli/internal/repo"
	"github.com/RodrigoPretes/falco/cli/internal/resource"
	"github.com/RodrigoPretes/falco/cli/internal/secretsfile"
)

// supFlags registra uma flag booleana por superintendência (--credito, --financeiro, ...).
func (a *app) supFlags(cmd *cobra.Command) map[string]*bool {
	out := map[string]*bool{}
	for _, s := range a.sups {
		out[s.Name] = cmd.Flags().Bool(s.Name, false, fmt.Sprintf("usa a chave da superintendência %s", s.DisplayName))
	}
	return out
}

// chosenSup resolve a superintendência informada no comando (--<sup> ou --superintendencia).
func (a *app) chosenSup(flags map[string]*bool, required bool) (catalog.Superintendencia, bool, error) {
	var chosen []string
	for name, set := range flags {
		if *set {
			chosen = append(chosen, name)
		}
	}
	if a.supFlag != "" {
		chosen = append(chosen, a.supFlag)
	}
	var names []string
	for _, s := range a.sups {
		names = append(names, "--"+s.Name)
	}
	switch {
	case len(chosen) == 0 && !required:
		return catalog.Superintendencia{}, false, nil
	case len(chosen) == 0:
		return catalog.Superintendencia{}, false, fmt.Errorf("informe a superintendência dona da chave: %s", strings.Join(names, " | "))
	case len(chosen) > 1:
		return catalog.Superintendencia{}, false, fmt.Errorf("informe só uma superintendência (recebi: %s)", strings.Join(chosen, ", "))
	}
	sup, ok := catalog.FindSuperintendencia(a.sups, chosen[0])
	if !ok {
		return sup, false, fmt.Errorf("superintendência '%s' não tem onboarding nesta versão do falco (%s)", chosen[0], strings.Join(names, ", "))
	}
	if sup.SopsKeyURL == "" {
		return sup, false, fmt.Errorf("superintendência %s sem chave de criptografia no config (onboard.sh %s key)", sup.Name, sup.Name)
	}
	return sup, true, nil
}

// checkRepoSup recusa usar a chave de uma superintendência dentro do repositório de outra:
// a pipeline daquele repositório não conseguiria descriptografar.
func checkRepoSup(root string, sup catalog.Superintendencia) error {
	repoSup := repo.Superintendencia(root)
	if repoSup != sup.Name {
		return fmt.Errorf("este repositório é da superintendência '%s', mas a chave pedida é de '%s': "+
			"a pipeline de %s não conseguiria descriptografar. Use --%s", repoSup, sup.Name, repoSup, repoSup)
	}
	return nil
}

// relToRoot converte o caminho informado (relativo ao diretório atual) para relativo à raiz do repo.
func relToRoot(root, arg string) (string, error) {
	abs, err := filepath.Abs(arg)
	if err != nil {
		return "", err
	}
	rel, err := filepath.Rel(root, abs)
	if err != nil || strings.HasPrefix(rel, "..") {
		return "", fmt.Errorf("%s está fora do repositório %s", arg, root)
	}
	return filepath.ToSlash(rel), nil
}

type fileDoc struct {
	Parameters struct {
		Secrets map[string]any `json:"secrets"`
	} `json:"parameters"`
	Sops map[string]any `json:"sops"`
}

func readDoc(path string) (fileDoc, error) {
	var d fileDoc
	raw, err := os.ReadFile(path)
	if err != nil {
		return d, err
	}
	if err := json.Unmarshal(raw, &d); err != nil {
		return d, fmt.Errorf("%s: JSON inválido: %w", path, err)
	}
	return d, nil
}

// resourceOf resolve o JSON do recurso a partir do argumento (aceita o próprio JSON ou o .secrets.json).
func resourceOf(root, arg string) (string, error) {
	rel, err := relToRoot(root, arg)
	if err != nil {
		return "", err
	}
	if secretsfile.IsSecretsFile(rel) {
		rel = secretsfile.ResourceFor(rel)
	}
	return rel, nil
}

// typeOf devolve o tipo do recurso pelo caminho e o campo de segredos dele.
func (a *app) typeOf(rel string) (catalog.ResourceType, catalog.Field, error) {
	m := resource.PathRE.FindStringSubmatch(rel)
	if m == nil {
		return catalog.ResourceType{}, catalog.Field{}, fmt.Errorf("%s: caminho fora da convenção <solution>/<hml|prd>/<tipo>/<nome>.json", rel)
	}
	t, ok := catalog.FindType(a.types, m[3])
	if !ok {
		return t, catalog.Field{}, fmt.Errorf("%s: tipo '%s' não existe no Falco", rel, m[3])
	}
	f, ok := t.SecretsField()
	if !ok {
		return t, f, fmt.Errorf("%s: o tipo %s não tem segredos", rel, t.Name)
	}
	return t, f, nil
}

func fieldNames(t catalog.ResourceType) []string {
	var out []string
	for _, f := range t.Fields {
		out = append(out, f.Name)
	}
	return out
}

// injectSecrets troca parameters.secrets do JSON pelo conteúdo do .secrets.json e remove o bloco sops
// (o arquivo é recriptografado inteiro em seguida). Preserva a ordem das chaves.
func injectSecrets(raw []byte, t catalog.ResourceType, field string, vars map[string]string) ([]byte, error) {
	doc, err := resource.DecodeOrdered(raw)
	if err != nil {
		return nil, err
	}
	pRaw, ok := doc.Get("parameters")
	if !ok {
		return nil, fmt.Errorf("JSON sem parameters")
	}
	params, err := resource.DecodeOrdered(pRaw.(json.RawMessage))
	if err != nil {
		return nil, err
	}
	params = params.SetInOrder(field, vars, fieldNames(t))
	doc = doc.SetInOrder("parameters", params, nil).Delete("sops")
	return resource.Encode(doc)
}

func (a *app) encryptCmd() *cobra.Command {
	var flags map[string]*bool
	cmd := &cobra.Command{
		Use:   "encrypt --<superintendencia> <arquivo>...",
		Short: "Criptografa as variáveis do <recurso>.secrets.json no JSON do recurso (sops) e apaga o arquivo",
		Long: "Lê o <recurso>.secrets.json, valida, grava as variáveis em parameters.secrets do JSON do recurso,\n" +
			"criptografa SÓ esses valores com a chave da superintendência (kv-falco-keys) e apaga o .secrets.json.\n" +
			"O arquivo é a lista completa: variável que saiu dele é removida do cofre no próximo apply.\n" +
			"Precisa de `az login` e de estar no grupo grp-falco-<superintendencia>-devs.\n\n" +
			"Exemplo: falco encrypt --credito pix/hml/keyvault/kv-credito-pix-hml.json",
		Args: cobra.MinimumNArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			sup, _, err := a.chosenSup(flags, true)
			if err != nil {
				return err
			}
			cwd, _ := os.Getwd()
			root, err := repo.Root(cwd)
			if err != nil {
				return err
			}
			if err := checkRepoSup(root, sup); err != nil {
				return err
			}
			for _, arg := range args {
				if err := a.encryptOne(cmd, root, sup, arg); err != nil {
					return err
				}
			}
			return nil
		},
	}
	flags = a.supFlags(cmd)
	return cmd
}

func (a *app) encryptOne(cmd *cobra.Command, root string, sup catalog.Superintendencia, arg string) error {
	rel, err := resourceOf(root, arg)
	if err != nil {
		return err
	}
	t, field, err := a.typeOf(rel)
	if err != nil {
		return err
	}
	full := filepath.Join(root, rel)
	secRel := secretsfile.PathFor(rel)
	secFull := filepath.Join(root, secRel)
	original, err := os.ReadFile(full)
	if err != nil {
		return err
	}

	if _, err := os.Stat(secFull); err != nil {
		// Sem .secrets.json: só criptografa o que já estiver em parameters.secrets.
		doc, err := readDoc(full)
		if err != nil {
			return err
		}
		switch {
		case doc.Sops != nil:
			return fmt.Errorf("%s já está criptografado e não há %s. Para mudar as variáveis: falco secrets --%s %s",
				rel, secRel, sup.Name, rel)
		case len(doc.Parameters.Secrets) == 0:
			return fmt.Errorf("%s: não achei %s com as variáveis (gere com: falco secrets --%s %s)", rel, secRel, sup.Name, rel)
		}
		if pending := resource.PendingSecrets(doc.Parameters.Secrets); len(pending) > 0 {
			return fmt.Errorf("%s: preencha o valor de %s antes de criptografar", rel, strings.Join(pending, ", "))
		}
	} else {
		vars, err := secretsfile.Read(secFull, field.KeyPattern)
		if err != nil {
			return err
		}
		updated, err := injectSecrets(original, t, field.Name, vars)
		if err != nil {
			return fmt.Errorf("%s: %w", rel, err)
		}
		if err := os.WriteFile(full, updated, 0o600); err != nil {
			return err
		}
	}

	restore := func(cause error) error {
		if werr := os.WriteFile(full, original, 0o644); werr != nil {
			return fmt.Errorf("%w (e não consegui restaurar %s: %v)", cause, rel, werr)
		}
		return fmt.Errorf("%w — %s voltou ao conteúdo anterior; %s foi mantido", cause, rel, secRel)
	}
	if err := a.sops.Encrypt(root, sup.SopsKeyURL, rel); err != nil {
		return restore(err)
	}
	after, err := readDoc(full)
	if err != nil {
		return restore(err)
	}
	for k, v := range after.Parameters.Secrets {
		if s, _ := v.(string); !strings.HasPrefix(s, "ENC[") {
			return restore(fmt.Errorf("%s: a variável %s não ficou criptografada", rel, k))
		}
	}
	if err := os.Chmod(full, 0o644); err != nil {
		return err
	}
	if err := os.Remove(secFull); err != nil && !os.IsNotExist(err) {
		return fmt.Errorf("criptografado, mas não consegui apagar %s: apague à mão (%w)", secRel, err)
	}
	fmt.Fprintf(cmd.OutOrStdout(), "✔ %s: %d variável(is) criptografada(s) com a chave %s de %s\n",
		rel, len(after.Parameters.Secrets), resource.KeyName(sup.SopsKeyURL), sup.DisplayName)
	if _, err := os.Stat(secFull); os.IsNotExist(err) {
		fmt.Fprintf(cmd.OutOrStdout(), "  %s apagado (texto puro)\n", secRel)
	}
	return nil
}

func (a *app) secretsCmd() *cobra.Command {
	var flags map[string]*bool
	cmd := &cobra.Command{
		Use:   "secrets --<superintendencia> <arquivo do recurso>",
		Short: "Recria o <recurso>.secrets.json com as variáveis atuais (descriptografa) para editar",
		Long: "Gera o <recurso>.secrets.json com o _leia-me e as variáveis atuais do recurso (sops decrypt, nada é\n" +
			"gravado no JSON do recurso). Edite o arquivo e rode falco encrypt de novo.",
		Args: cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			sup, _, err := a.chosenSup(flags, true)
			if err != nil {
				return err
			}
			cwd, _ := os.Getwd()
			root, err := repo.Root(cwd)
			if err != nil {
				return err
			}
			if err := checkRepoSup(root, sup); err != nil {
				return err
			}
			rel, err := resourceOf(root, args[0])
			if err != nil {
				return err
			}
			_, field, err := a.typeOf(rel)
			if err != nil {
				return err
			}
			secRel := secretsfile.PathFor(rel)
			if _, err := os.Stat(filepath.Join(root, secRel)); err == nil {
				return fmt.Errorf("%s já existe: edite ele e rode falco encrypt --%s %s", secRel, sup.Name, rel)
			}
			full := filepath.Join(root, rel)
			doc, err := readDoc(full)
			if err != nil {
				return err
			}
			raw, err := os.ReadFile(full)
			if err != nil {
				return err
			}
			if doc.Sops != nil {
				if raw, err = a.sops.Decrypt(root, rel); err != nil {
					return err
				}
			}
			var plain struct {
				Parameters map[string]any `json:"parameters"`
			}
			if err := json.Unmarshal(raw, &plain); err != nil {
				return fmt.Errorf("%s: %w", rel, err)
			}
			vars := map[string]string{}
			if m, ok := plain.Parameters[field.Name].(map[string]any); ok {
				for k, v := range m {
					vars[k] = fmt.Sprint(v)
				}
			}
			m := resource.PathRE.FindStringSubmatch(rel)
			name, _ := plain.Parameters["name"].(string)
			content, err := secretsfile.Render(secretsfile.Info{
				ResourceName: name, ResourcePath: rel, Superintendencia: sup.Name,
				DisplayName: sup.DisplayName, Environment: m[2],
			}, vars)
			if err != nil {
				return err
			}
			if err := secretsfile.Write(filepath.Join(root, secRel), content); err != nil {
				return err
			}
			fmt.Fprintf(cmd.OutOrStdout(), "✔ %s criado com %d variável(is) — texto puro, fora do Git\n", secRel, len(vars))
			fmt.Fprintf(cmd.OutOrStdout(), "  Edite e rode: falco encrypt --%s %s\n", sup.Name, rel)
			return nil
		},
	}
	flags = a.supFlags(cmd)
	return cmd
}

func (a *app) editCmd() *cobra.Command {
	var flags map[string]*bool
	cmd := &cobra.Command{
		Use:   "edit [--<superintendencia>] <arquivo>",
		Short: "Edita um JSON já criptografado (sops edit) sem quebrar o MAC",
		Long:  "Para mudar as variáveis de ambiente prefira falco secrets + falco encrypt.",
		Args:  cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			sup, given, err := a.chosenSup(flags, false)
			if err != nil {
				return err
			}
			cwd, _ := os.Getwd()
			root, err := repo.Root(cwd)
			if err != nil {
				return err
			}
			rel, err := relToRoot(root, args[0])
			if err != nil {
				return err
			}
			doc, err := readDoc(filepath.Join(root, rel))
			if err != nil {
				return err
			}
			if doc.Sops == nil {
				return fmt.Errorf("%s não está criptografado: edite direto no editor", rel)
			}
			if given {
				if err := checkRepoSup(root, sup); err != nil {
					return err
				}
			}
			return a.sops.Edit(root, rel)
		},
	}
	flags = a.supFlags(cmd)
	return cmd
}
