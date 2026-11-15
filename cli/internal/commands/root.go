// Package commands define os comandos da CLI `falco`.
package commands

import (
	"errors"
	"fmt"
	"os"
	"strings"

	"github.com/mattn/go-isatty"
	"github.com/spf13/cobra"

	falco "github.com/RodrigoPretes/falco"
	"github.com/RodrigoPretes/falco/cli/internal/catalog"
	"github.com/RodrigoPretes/falco/cli/internal/repo"
	"github.com/RodrigoPretes/falco/cli/internal/resource"
	"github.com/RodrigoPretes/falco/cli/internal/sops"
	"github.com/RodrigoPretes/falco/cli/internal/wizard"
)

// Version é a tag do Falco deste binário (injetada no build: -ldflags "-X .../commands.Version=vX.Y.Z").
var Version = "dev"

// newSopsRunner cria o executor do sops (os testes trocam por um falso).
var newSopsRunner = func() sops.Runner { return sops.CLI{} }

// ErrCancelled é devolvido quando o dev cancela o modo interativo.
var ErrCancelled = wizard.ErrCancelled

type app struct {
	types    []catalog.ResourceType
	sups     []catalog.Superintendencia
	regions  catalog.Regions
	networks catalog.Networks
	domains  catalog.Domains
	roles    catalog.Roles
	sops     sops.Runner
	supFlag  string
}

// repoCtx é o repositório da superintendência onde a CLI está rodando.
type repoCtx struct {
	root  string
	sup   catalog.Superintendencia
	known bool // tem onboarding (config embutido neste binário)
}

func (a *app) repoContext() (repoCtx, error) {
	cwd, err := os.Getwd()
	if err != nil {
		return repoCtx{}, err
	}
	root, err := repo.Root(cwd)
	if err != nil {
		return repoCtx{}, err
	}
	name := a.supFlag
	if name == "" {
		name = repo.Superintendencia(root)
	}
	sup, known := catalog.FindSuperintendencia(a.sups, name)
	if !known {
		sup = catalog.Superintendencia{Name: name, DisplayName: name}
	}
	return repoCtx{root: root, sup: sup, known: known}, nil
}

func (a *app) warnUnknown(rc repoCtx) {
	if !rc.known {
		var names []string
		for _, s := range a.sups {
			names = append(names, s.Name)
		}
		fmt.Fprintf(os.Stderr, "aviso: '%s' não é uma superintendência conhecida por esta versão do falco (%s). "+
			"Use --superintendencia ou atualize a CLI.\n", rc.sup.Name, strings.Join(names, ", "))
	}
}

func (a *app) warnVersion(rc repoCtx) {
	wf := repo.WorkflowVersion(rc.root)
	if Version == "dev" || wf == "" || wf == Version {
		return
	}
	fmt.Fprintf(os.Stderr, "aviso: o repositório usa o Falco %s e esta CLI é a %s; os JSONs podem não bater com o "+
		"que a pipeline espera. Baixe a CLI %s.\n", wf, Version, wf)
}

// NewRoot monta a árvore de comandos.
func NewRoot() (*cobra.Command, error) {
	types, err := catalog.LoadTypes(falco.Schemas)
	if err != nil {
		return nil, err
	}
	sups, err := catalog.LoadSuperintendencias(falco.Superintendencias)
	if err != nil {
		return nil, err
	}
	regions, err := catalog.LoadRegions(falco.Regions)
	if err != nil {
		return nil, err
	}
	networks, err := catalog.LoadNetworks(falco.Networks, regions)
	if err != nil {
		return nil, err
	}
	domains, err := catalog.LoadDomains(falco.Domains)
	if err != nil {
		return nil, err
	}
	roles, err := catalog.LoadRoles(falco.Roles)
	if err != nil {
		return nil, err
	}
	a := &app{types: types, sups: sups, regions: regions, networks: networks, domains: domains, roles: roles,
		sops: newSopsRunner()}

	root := &cobra.Command{
		Use:   "falco",
		Short: "Falco — infraestrutura como código das superintendências",
		Long: "Gera os JSONs de recurso no repositório da superintendência (sem Terraform, sem falar com o Azure).\n" +
			"Sem argumentos: modo interativo (solution → ambiente → região → recurso → nome).",
		SilenceUsage:  true,
		SilenceErrors: true,
		Args:          cobra.NoArgs,
		RunE:          func(cmd *cobra.Command, _ []string) error { return a.runWizard(cmd) },
	}
	root.PersistentFlags().StringVarP(&a.supFlag, "superintendencia", "s", "",
		"superintendência (padrão: nome do repositório no remote origin)")
	root.AddCommand(a.newCmd(), a.encryptCmd(), a.secretsCmd(), a.editCmd(), a.validateCmd(), a.initCmd(), a.versionCmd())
	return root, nil
}

func accessible() bool {
	return os.Getenv("FALCO_ACCESSIBLE") == "1" || !isatty.IsTerminal(os.Stdin.Fd())
}

func (a *app) runWizard(cmd *cobra.Command) error {
	rc, err := a.repoContext()
	if err != nil {
		return err
	}
	a.warnUnknown(rc)
	a.warnVersion(rc)
	w := &wizard.Wizard{
		Root:       rc.root,
		Sup:        rc.sup.Name,
		SupDisplay: rc.sup.DisplayName,
		Types:      a.types,
		Regions:    a.regions,
		Networks:   a.networks,
		Domains:    a.domains,
		Roles:      a.roles,
		Accessible: accessible(),
	}
	req, err := w.Run()
	if err != nil {
		return err
	}
	return a.write(cmd, rc, req)
}

// validator monta o validador com os catálogos embutidos nesta versão.
func (a *app) validator(rc repoCtx) *resource.Validator {
	v := &resource.Validator{Root: rc.root, Types: a.types, Networks: &a.networks, Domains: a.domains, Roles: a.roles}
	if rc.known {
		v.Superintendencia = &rc.sup
	}
	return v
}

func (a *app) write(cmd *cobra.Command, rc repoCtx, req resource.Request) error {
	if probs := a.validator(rc).RequestProblems(req); len(probs) > 0 {
		return fmt.Errorf("parâmetros inválidos:\n  %s", strings.Join(probs, "\n  "))
	}
	files, err := resource.Plan(rc.root, req)
	if err != nil {
		return err
	}
	if err := resource.WriteFiles(rc.root, files); err != nil {
		return err
	}
	out := cmd.OutOrStdout()
	fmt.Fprintln(out)
	var main, secrets string
	for _, f := range files {
		note := ""
		switch f.Kind {
		case resource.KindSecrets:
			secrets = f.Path
			note = "   (variáveis em texto puro — NÃO vai para o Git)"
		case resource.KindSolution:
			main = f.Path
			note = fmt.Sprintf("   (resource group %s em %s)", req.Ctx.ResourceGroup(), a.regions.ResourceGroup)
		default:
			main = f.Path
			if req.Ctx.Region != "" {
				note = "   (região " + req.Ctx.Region + ")"
			}
		}
		fmt.Fprintf(out, "✔ criado %s%s\n", f.Path, note)
	}
	steps := []string{}
	if secrets != "" {
		steps = append(steps,
			fmt.Sprintf("Escreva as variáveis em %s (\"NOME\": \"valor real\"; o arquivo explica)", secrets),
			fmt.Sprintf("falco encrypt --%s %s", rc.sup.Name, main))
	}
	branch := "feat/" + req.Ctx.Solution
	if req.Name != "" {
		branch = "feat/" + req.Name
	}
	steps = append(steps,
		"falco validate",
		fmt.Sprintf("git checkout -b %s && git add . && git commit -m \"feat: %s\" && git push -u origin HEAD",
			branch, strings.TrimPrefix(branch, "feat/")),
		"Abra o PR para a main: o Falco valida, roda o plan e deixa uma mensagem no PR. Com o plan verde, comente `falco apply`",
	)
	fmt.Fprintln(out, "\nPróximos passos:")
	for i, s := range steps {
		fmt.Fprintf(out, "  %d. %s\n", i+1, s)
	}
	return nil
}

// IsCancelled diz se o erro foi cancelamento do dev.
func IsCancelled(err error) bool { return errors.Is(err, ErrCancelled) }
