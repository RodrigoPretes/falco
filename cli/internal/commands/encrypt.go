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
	"github.com/RodrigoPretes/falco/cli/internal/sops"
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

func (a *app) encryptCmd() *cobra.Command {
	var flags map[string]*bool
	cmd := &cobra.Command{
		Use:   "encrypt --<superintendencia> <arquivo>...",
		Short: "Criptografa os segredos do JSON com a chave da superintendência (sops)",
		Long: "Criptografa SÓ os valores de parameters.secrets com a chave da superintendência no kv-falco-keys.\n" +
			"Precisa de `az login` e de estar no grupo grp-falco-<superintendencia>-devs.\n\n" +
			"Exemplo: falco encrypt --credito emprestimos/hml/keyvault/kv-credito-emprest-hml.json",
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
				rel, err := relToRoot(root, arg)
				if err != nil {
					return err
				}
				full := filepath.Join(root, rel)
				doc, err := readDoc(full)
				if err != nil {
					return err
				}
				if len(doc.Parameters.Secrets) == 0 {
					fmt.Fprintf(cmd.OutOrStdout(), "– %s: sem segredos, nada para criptografar\n", rel)
					continue
				}
				if doc.Sops != nil {
					return fmt.Errorf("%s já está criptografado. Para alterar: falco edit --%s %s", rel, sup.Name, rel)
				}
				if pending := resource.PendingSecrets(doc.Parameters.Secrets); len(pending) > 0 {
					return fmt.Errorf("%s: preencha o valor de %s antes de criptografar (está %s ou vazio)",
						rel, strings.Join(pending, ", "), resource.Placeholder)
				}
				if err := sops.Run(root, sops.EncryptArgs(sup.SopsKeyURL, rel)); err != nil {
					return err
				}
				after, err := readDoc(full)
				if err != nil {
					return err
				}
				for k, v := range after.Parameters.Secrets {
					if s, _ := v.(string); !strings.HasPrefix(s, "ENC[") {
						return fmt.Errorf("%s: o segredo %s não ficou criptografado — confira o arquivo antes de commitar", rel, k)
					}
				}
				fmt.Fprintf(cmd.OutOrStdout(), "✔ %s criptografado com a chave %s de %s (%d segredo(s))\n", rel, resource.KeyName(sup.SopsKeyURL), sup.DisplayName, len(after.Parameters.Secrets))
			}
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
				return fmt.Errorf("%s não está criptografado: edite direto no editor e rode falco encrypt", rel)
			}
			if given {
				if err := checkRepoSup(root, sup); err != nil {
					return err
				}
			}
			return sops.Run(root, sops.EditArgs(rel))
		},
	}
	flags = a.supFlags(cmd)
	return cmd
}
