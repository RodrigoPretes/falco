package commands

import (
	"fmt"
	"strings"

	"github.com/spf13/cobra"

	"github.com/RodrigoPretes/falco/cli/internal/catalog"
	"github.com/RodrigoPretes/falco/cli/internal/resource"
)

func (a *app) newCmd() *cobra.Command {
	var solution, env, name, region string
	var sets []string
	var typeNames []string
	for _, t := range a.types {
		typeNames = append(typeNames, t.Name)
	}
	cmd := &cobra.Command{
		Use:   "new [tipo]",
		Short: "Cria o JSON de um recurso (sem argumentos: modo interativo)",
		Long: "Cria <solution>/<ambiente>/<tipo>/<nome>.json (e o JSON da solution, se ela ainda não existir no ambiente).\n\n" +
			"Tipos: " + strings.Join(typeNames, ", ") + "\n\n" +
			"Exemplo:\n  falco new keyvault --solution emprestimos --env hml --region eastus2 \\\n" +
			"    --set secrets=DB-PASSWORD,API-KEY   (semeia os nomes no <recurso>.secrets.json)",
		Args:      cobra.MaximumNArgs(1),
		ValidArgs: typeNames,
		RunE: func(cmd *cobra.Command, args []string) error {
			if len(args) == 0 {
				return a.runWizard(cmd)
			}
			t, ok := catalog.FindType(a.types, args[0])
			if !ok {
				return fmt.Errorf("tipo '%s' não existe (tipos: %s)", args[0], strings.Join(typeNames, ", "))
			}
			solType, _ := catalog.FindType(a.types, "solution")
			rc, err := a.repoContext()
			if err != nil {
				return err
			}
			a.warnUnknown(rc)
			a.warnVersion(rc)

			if solution == "" || env == "" {
				return fmt.Errorf("informe --solution e --env (ou rode sem argumentos para o modo interativo)")
			}
			if env != "hml" && env != "prd" {
				return fmt.Errorf("--env deve ser hml ou prd")
			}
			solField, _ := solType.Field(catalog.FieldSolution)
			if _, err := resource.ParseValue(solField, solution); err != nil {
				return err
			}
			if region == "" {
				region = a.regions.Default(env)
			}
			if !a.regions.Has(region) {
				return fmt.Errorf("--region %s não é oferecida (regiões: %s)", region, strings.Join(a.regions.Names(), ", "))
			}
			ctx := resource.Context{Superintendencia: rc.sup.Name, Solution: solution, Environment: env, Region: region}
			if f, ok := t.Field(catalog.FieldName); ok {
				if name == "" {
					name = resource.Suggest(f, ctx)
				}
				if _, err := resource.ParseValue(f, name); err != nil {
					return err
				}
			}
			values := resource.Defaults(t)
			// Domínio: o padrão depende do ambiente (1º de config/domains.json).
			for _, f := range t.Fields {
				if f.Kind == catalog.KindDomain && len(a.domains[env]) > 0 {
					values[f.Name] = a.domains[env][0]
				}
			}
			// Sugestões (x-falco-suggest) dos demais campos, como o nome: o --set sobrescreve.
			for _, f := range t.Fields {
				if f.Name != catalog.FieldName && f.Suggest != "" {
					if _, ok := values[f.Name]; !ok {
						values[f.Name] = resource.Suggest(f, ctx)
					}
				}
			}
			for _, s := range sets {
				if err := resource.ApplySet(t, values, s); err != nil {
					return err
				}
			}
			resource.PruneInapplicable(t, values)
			if missing := resource.MissingRequired(t, name, values); len(missing) > 0 {
				return fmt.Errorf("faltam parâmetros obrigatórios: %s (use --set)", strings.Join(missing, ", "))
			}
			return a.write(cmd, rc, resource.Request{Ctx: ctx, SupDisplay: rc.sup.DisplayName, Type: t,
				SolutionType: solType, Name: name, Values: values})
		},
	}
	cmd.Flags().StringVar(&solution, "solution", "", "solution/projeto (ex.: emprestimos)")
	cmd.Flags().StringVar(&env, "env", "", "ambiente: hml ou prd")
	cmd.Flags().StringVar(&name, "name", "", "nome do recurso (padrão: sugestão pela convenção)")
	cmd.Flags().StringVar(&region, "region", "", "região dos recursos (padrão: eastus2 em hml, brazilsouth em prd)")
	cmd.Flags().StringArrayVar(&sets, "set", nil, "parâmetro chave=valor (repetível; objetos: secrets.NOME=valor, tags.k=v)")
	return cmd
}
