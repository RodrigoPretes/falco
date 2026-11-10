package commands

import (
	"bytes"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"text/template"

	"github.com/spf13/cobra"

	falco "github.com/RodrigoPretes/falco"
	"github.com/RodrigoPretes/falco/cli/internal/catalog"
	"github.com/RodrigoPretes/falco/cli/internal/repo"
	"github.com/RodrigoPretes/falco/cli/internal/resource"
	"github.com/RodrigoPretes/falco/cli/internal/secretsfile"
)

func (a *app) validateCmd() *cobra.Command {
	return &cobra.Command{
		Use:   "validate [arquivo...]",
		Short: "Valida os JSONs do repositório (mesmas regras da pipeline)",
		Long: "Valida caminho, schema, nome, existência da solution e criptografia dos segredos.\n" +
			"Sem argumentos valida todos os arquivos das pastas de solution.",
		RunE: func(cmd *cobra.Command, args []string) error {
			rc, err := a.repoContext()
			if err != nil {
				return err
			}
			a.warnVersion(rc)
			v := &resource.Validator{Root: rc.root, Types: a.types}
			if rc.known {
				v.Superintendencia = &rc.sup
			} else {
				a.warnUnknown(rc)
			}
			files := []string{}
			if len(args) == 0 {
				if files, err = resource.ResourceFiles(rc.root); err != nil {
					return err
				}
			} else {
				for _, arg := range args {
					rel, err := relToRoot(rc.root, arg)
					if err != nil {
						return err
					}
					files = append(files, rel)
				}
			}
			var problems []resource.Problem
			for _, f := range files {
				problems = append(problems, v.ValidateFile(f)...)
			}
			out := cmd.OutOrStdout()
			for _, p := range problems {
				fmt.Fprintf(out, "✘ %s\n", p)
			}
			if pending, err := resource.SecretsFiles(rc.root); err == nil {
				for _, f := range pending {
					fmt.Fprintf(out, "⚠ %s: variáveis ainda não criptografadas (falco encrypt --%s %s)\n",
						f, rc.sup.Name, secretsfile.ResourceFor(f))
				}
			}
			if len(problems) > 0 {
				return fmt.Errorf("%d problema(s) em %d arquivo(s)", len(problems), len(files))
			}
			fmt.Fprintf(out, "✔ %d arquivo(s) válido(s)\n", len(files))
			return nil
		},
	}
}

type initData struct {
	Name, DisplayName, Owner, SopsKeyURL, FalcoVersion string
}

func (a *app) initCmd() *cobra.Command {
	var keyURL, version, owner string
	var force bool
	cmd := &cobra.Command{
		Use:   "init [superintendencia]",
		Short: "Cria a estrutura do repositório de uma superintendência (workflow, .sops.yaml, .gitignore, README)",
		Args:  cobra.MaximumNArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			cwd, _ := os.Getwd()
			root := cwd
			if r, err := repo.Root(cwd); err == nil {
				root = r
			}
			name := a.supFlag
			if len(args) == 1 {
				name = args[0]
			}
			if name == "" {
				name = repo.Superintendencia(root)
			}
			sup, known := catalog.FindSuperintendencia(a.sups, name)
			if !known {
				sup = catalog.Superintendencia{Name: name, DisplayName: name}
			}
			data := initData{Name: sup.Name, DisplayName: sup.DisplayName, Owner: sup.Owner(), SopsKeyURL: sup.SopsKeyURL, FalcoVersion: Version}
			if keyURL != "" {
				data.SopsKeyURL = keyURL
			}
			if version != "" {
				data.FalcoVersion = version
			}
			if owner != "" {
				data.Owner = owner
			}
			switch {
			case data.SopsKeyURL == "":
				return fmt.Errorf("sem chave SOPS para %s: rode onboard.sh %s key ou informe --sops-key-url", name, name)
			case data.FalcoVersion == "" || data.FalcoVersion == "dev":
				return fmt.Errorf("informe --falco-version (ex.: v0.2.0): esta CLI é de desenvolvimento")
			case data.Owner == "":
				return fmt.Errorf("informe --owner (dono dos repositórios no GitHub)")
			}

			base := "templates/superintendencia"
			return fs.WalkDir(falco.Templates, base, func(p string, d fs.DirEntry, err error) error {
				if err != nil || d.IsDir() {
					return err
				}
				raw, err := fs.ReadFile(falco.Templates, p)
				if err != nil {
					return err
				}
				// *.tmpl é renderizado (text/template); o resto (ex.: .github/falco.png, o mascote) é copiado como está.
				content := raw
				if strings.HasSuffix(p, ".tmpl") {
					tpl, err := template.New(p).Option("missingkey=error").Parse(string(raw))
					if err != nil {
						return err
					}
					var buf bytes.Buffer
					if err := tpl.Execute(&buf, data); err != nil {
						return err
					}
					content = buf.Bytes()
				}
				rel := strings.TrimSuffix(strings.TrimPrefix(p, base+"/"), ".tmpl")
				dest := filepath.Join(root, filepath.FromSlash(rel))
				if _, err := os.Stat(dest); err == nil && !force {
					fmt.Fprintf(cmd.OutOrStdout(), "– %s já existe (use --force para sobrescrever)\n", rel)
					return nil
				}
				if err := os.MkdirAll(filepath.Dir(dest), 0o755); err != nil {
					return err
				}
				if err := os.WriteFile(dest, content, 0o644); err != nil {
					return err
				}
				fmt.Fprintf(cmd.OutOrStdout(), "✔ %s\n", rel)
				return nil
			})
		},
	}
	cmd.Flags().StringVar(&keyURL, "sops-key-url", "", "URL da chave SOPS (padrão: config da superintendência)")
	cmd.Flags().StringVar(&version, "falco-version", "", "versão do Falco no workflow (padrão: versão desta CLI)")
	cmd.Flags().StringVar(&owner, "owner", "", "dono dos repositórios no GitHub (padrão: config da superintendência)")
	cmd.Flags().BoolVar(&force, "force", false, "sobrescreve arquivos existentes")
	return cmd
}

func (a *app) versionCmd() *cobra.Command {
	return &cobra.Command{
		Use:   "version",
		Short: "Mostra a versão da CLI e a do Falco usada pelo repositório",
		Args:  cobra.NoArgs,
		Run: func(cmd *cobra.Command, _ []string) {
			out := cmd.OutOrStdout()
			fmt.Fprintf(out, "falco %s\n", Version)
			var names []string
			for _, s := range a.sups {
				names = append(names, s.Name)
			}
			fmt.Fprintf(out, "superintendências: %s\n", strings.Join(names, ", "))
			if rc, err := a.repoContext(); err == nil {
				if wf := repo.WorkflowVersion(rc.root); wf != "" {
					fmt.Fprintf(out, "repositório %s usa o Falco %s\n", rc.sup.Name, wf)
				}
				a.warnVersion(rc)
			}
		},
	}
}
