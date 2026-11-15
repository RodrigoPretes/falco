// Package wizard é o modo interativo da CLI: solution → ambiente → região → tipo → nome → campos obrigatórios.
// As perguntas de cada tipo vêm do schema (x-falco-prompt, enum, default, description, x-falco-ask).
package wizard

import (
	"errors"
	"fmt"
	"io"
	"os"
	"strings"

	"github.com/charmbracelet/huh"

	"github.com/RodrigoPretes/falco/cli/internal/catalog"
	"github.com/RodrigoPretes/falco/cli/internal/repo"
	"github.com/RodrigoPretes/falco/cli/internal/resource"
)

// ErrCancelled: o dev cancelou (Ctrl+C ou respondeu não na confirmação).
var ErrCancelled = errors.New("cancelado")

const newSolution = "\x00nova"

// Wizard guarda o contexto fixo da sessão.
type Wizard struct {
	Root       string
	Sup        string // nome técnico (credito)
	SupDisplay string // nome de exibição (Crédito)
	Types      []catalog.ResourceType
	Regions    catalog.Regions
	Networks   catalog.Networks
	Domains    catalog.Domains
	Roles      catalog.Roles
	Accessible bool // modo texto puro (leitores de tela, terminais sem suporte, testes)
}

// oneByteReader lê 1 byte por vez: no modo acessível o huh cria um leitor bufferizado por pergunta, e com stdin
// redirecionado (pipe) a primeira pergunta engoliria as respostas das seguintes.
type oneByteReader struct{ r io.Reader }

func (o oneByteReader) Read(p []byte) (int, error) {
	if len(p) == 0 {
		return 0, nil
	}
	return o.r.Read(p[:1])
}

func (w *Wizard) ask(fields ...huh.Field) error {
	form := huh.NewForm(huh.NewGroup(fields...)).WithAccessible(w.Accessible).WithShowHelp(true)
	if w.Accessible {
		form = form.WithInput(oneByteReader{os.Stdin})
	}
	err := form.Run()
	if errors.Is(err, huh.ErrUserAborted) {
		return ErrCancelled
	}
	return err
}

// input pergunta um texto com valor padrão e valida. No modo acessível o huh não usa o valor pré-preenchido
// quando o dev só aperta Enter: lá o padrão é aplicado aqui. Revalida no fim (terminal sem suporte, stdin fechado).
func (w *Wizard) input(title, desc, def string, validate func(string) error) (string, error) {
	value := def
	check := validate
	if w.Accessible {
		value = ""
		if def != "" {
			desc = strings.TrimSpace(desc + "\n(Enter = " + def + ")")
			check = func(s string) error {
				if strings.TrimSpace(s) == "" {
					s = def
				}
				return validate(s)
			}
		}
	}
	if err := w.ask(huh.NewInput().Title(title).Description(desc).Value(&value).Validate(check)); err != nil {
		return "", err
	}
	value = strings.TrimSpace(value)
	if value == "" && w.Accessible {
		value = def
	}
	return value, validate(value)
}

// selectOne pergunta uma opção com a primeira (ou def) pré-selecionada. As opções vêm com o padrão primeiro, então
// no modo acessível o "1" é sempre o padrão.
func (w *Wizard) selectOne(title, desc string, opts []huh.Option[string], def string) (string, error) {
	value := def
	if value == "" && len(opts) > 0 {
		value = opts[0].Value
	}
	if err := w.ask(huh.NewSelect[string]().Title(title).Description(desc).Options(opts...).Value(&value)); err != nil {
		return "", err
	}
	return value, nil
}

// Run conduz as perguntas e devolve o pedido (ainda sem gravar nada).
func (w *Wizard) Run() (resource.Request, error) {
	var req resource.Request
	solType, ok := catalog.FindType(w.Types, "solution")
	if !ok {
		return req, errors.New("schema do tipo solution não encontrado")
	}
	req.SolutionType = solType
	req.SupDisplay = w.SupDisplay
	req.Ctx.Superintendencia = w.Sup

	fmt.Printf("Falco · superintendência %s\n\n", w.SupDisplay)

	// 1. Solution
	solutions, err := repo.Solutions(w.Root)
	if err != nil {
		return req, err
	}
	choice := newSolution
	if len(solutions) > 0 {
		opts := []huh.Option[string]{}
		for _, s := range solutions {
			opts = append(opts, huh.NewOption(s, s))
		}
		opts = append(opts, huh.NewOption("+ nova solution", newSolution))
		if choice, err = w.selectOne("Solution",
			"Projeto da superintendência onde o recurso vai ficar (vira o resource group).", opts, ""); err != nil {
			return req, err
		}
	}
	if choice == newSolution {
		f, _ := solType.Field(catalog.FieldSolution)
		name, err := w.input("Nome da nova solution",
			fmt.Sprintf("Ex.: emprestimos → resource group rg-%s-emprestimos-<ambiente>. Minúsculas, números e hífen.", w.Sup),
			"", func(s string) error {
				_, err := resource.ParseValue(catalog.Field{Name: "solution", Kind: catalog.KindString, Pattern: f.Pattern, Required: true}, s)
				return err
			})
		if err != nil {
			return req, err
		}
		choice = name
	}
	req.Ctx.Solution = choice

	// 2. Ambiente
	envOpts := []huh.Option[string]{}
	for _, e := range resource.Environments {
		envOpts = append(envOpts, huh.NewOption(resource.EnvironmentLabel(e), e))
	}
	if req.Ctx.Environment, err = w.selectOne("Ambiente", "", envOpts, ""); err != nil {
		return req, err
	}
	env := req.Ctx.Environment

	// 3. Região (padrão do ambiente primeiro)
	def := w.Regions.Default(env)
	regionOpts := []huh.Option[string]{}
	for _, r := range w.Regions.List {
		label := fmt.Sprintf("%s — %s", r.Name, r.Label)
		if r.Name == def {
			label += fmt.Sprintf(" (padrão %s)", env)
			regionOpts = append([]huh.Option[string]{huh.NewOption(label, r.Name)}, regionOpts...)
			continue
		}
		regionOpts = append(regionOpts, huh.NewOption(label, r.Name))
	}
	if req.Ctx.Region, err = w.selectOne("Região",
		fmt.Sprintf("Onde os recursos vão ficar. O resource group fica sempre em %s.", w.Regions.ResourceGroup),
		regionOpts, def); err != nil {
		return req, err
	}
	solMissing := !repo.Exists(w.Root, resource.SolutionFilePath(req.Ctx))

	// 4. Tipo de recurso
	typeOpts := []huh.Option[string]{}
	for _, t := range w.Types {
		if t.Name != "solution" {
			typeOpts = append(typeOpts, huh.NewOption(t.Label(), t.Name))
		}
	}
	if solMissing {
		typeOpts = append(typeOpts, huh.NewOption("solution — só o resource group", "solution"))
	}
	if len(typeOpts) == 0 {
		return req, fmt.Errorf("a solution %s já existe em %s e não há outros tipos de recurso", req.Ctx.Solution, env)
	}
	desc := ""
	if solMissing {
		desc = fmt.Sprintf("A solution %s ainda não existe em %s: o JSON dela (resource group %s, em %s) será criado junto.",
			req.Ctx.Solution, env, req.Ctx.ResourceGroup(), w.Regions.ResourceGroup)
	}
	typeName, err := w.selectOne("Tipo de recurso", desc, typeOpts, "")
	if err != nil {
		return req, err
	}
	req.Type, _ = catalog.FindType(w.Types, typeName)

	// 5. Nome do recurso
	if f, ok := req.Type.Field(catalog.FieldName); ok {
		if req.Name, err = w.input(f.Prompt, f.Description, resource.Suggest(f, req.Ctx),
			func(s string) error { _, err := resource.ParseValue(f, s); return err }); err != nil {
			return req, err
		}
	}

	// 6. Só os campos obrigatórios (ou x-falco-ask); o resto vai com o default do schema e é editável no arquivo.
	req.Values = resource.Defaults(req.Type)
	for _, f := range req.Type.Fields {
		if !f.Applies(req.Values) {
			delete(req.Values, f.Name)
			continue
		}
		if !f.Asked() {
			continue
		}
		if _, ok := req.Values[f.Name]; !ok && f.Suggest != "" {
			req.Values[f.Name] = resource.Suggest(f, req.Ctx)
		}
		v, err := w.askField(f, req)
		if err != nil {
			return req, err
		}
		if v != nil {
			req.Values[f.Name] = v
		} else {
			delete(req.Values, f.Name)
		}
	}

	// 7. Confirmação
	files, err := resource.Plan(w.Root, req)
	if err != nil {
		return req, err
	}
	var paths []string
	for _, f := range files {
		line := "  " + f.Path
		if f.Kind == resource.KindSecrets {
			line += "   (variáveis em texto puro, fora do Git)"
		}
		paths = append(paths, line)
	}
	ok = true
	if err := w.ask(huh.NewConfirm().
		Title("Criar os arquivos?").
		Description(strings.Join(paths, "\n")).
		Affirmative("Sim").Negative("Não").
		Value(&ok)); err != nil {
		return req, err
	}
	if !ok {
		return req, ErrCancelled
	}
	return req, nil
}

// optionalOpts começa a lista de opções com "(não definir)" quando o campo é opcional.
func optionalOpts(f catalog.Field) []huh.Option[string] {
	if f.Required {
		return []huh.Option[string]{}
	}
	return []huh.Option[string]{huh.NewOption("(não definir)", "")}
}

// pick pergunta uma opção de catálogo; vazio = não definir (só em campo opcional).
func (w *Wizard) pick(f catalog.Field, opts []huh.Option[string], desc string) (any, error) {
	value, err := w.selectOne(f.Prompt, desc, opts, "")
	if err != nil || value == "" {
		return nil, err
	}
	return value, nil
}

func (w *Wizard) askField(f catalog.Field, req resource.Request) (any, error) {
	title := f.Prompt
	// Campo condicional (x-falco-when) é obrigatório quando vale (if/then no schema): não marca como opcional.
	if !f.Required && len(f.When) == 0 {
		title += " (opcional)"
	}
	env := req.Ctx.Environment
	switch f.Kind {
	case catalog.KindSubnet:
		subnets := w.Networks.SubnetsFor(env, f.SubnetPurpose, req.Ctx.Region)
		if len(subnets) == 0 {
			if !f.Required {
				return nil, nil
			}
			return nil, fmt.Errorf("não há subnet de %s em %s/%s no catálogo do Falco (config/networks.json): "+
				"escolha outra região ou peça a subnet à Plataforma", f.SubnetPurpose, env, req.Ctx.Region)
		}
		opts := optionalOpts(f)
		for _, s := range subnets {
			label := s.Key
			if s.Label != "" {
				label += " — " + s.Label
			}
			opts = append(opts, huh.NewOption(label, s.Key))
		}
		return w.pick(f, opts, f.Description)

	case catalog.KindDomain:
		opts := optionalOpts(f)
		for i, d := range w.Domains[env] {
			label := d
			if i == 0 {
				label += " (padrão)"
			}
			opts = append(opts, huh.NewOption(label, d))
		}
		if len(opts) == 0 {
			return nil, fmt.Errorf("não há domínio configurado para %s (config/domains.json)", env)
		}
		return w.pick(f, opts, f.Description)

	case catalog.KindRef:
		refType := f.RefType(req.Values)
		if refType == "resourcegroup" || refType == "" {
			return nil, nil
		}
		names, err := resource.ExistingNames(w.Root, req.Ctx, refType)
		if err != nil {
			return nil, err
		}
		if len(names) == 0 {
			if !f.Required {
				return nil, nil
			}
			return nil, fmt.Errorf("não existe nenhum %s em %s/%s: crie o %s antes (falco new %s)",
				refType, req.Ctx.Solution, env, refType, refType)
		}
		opts := optionalOpts(f)
		for _, n := range names {
			opts = append(opts, huh.NewOption(n, n))
		}
		return w.pick(f, opts, f.Description)

	case catalog.KindRole:
		opts := optionalOpts(f)
		target := fmt.Sprint(req.Values["target_type"])
		for _, r := range w.Roles {
			if _, hasTarget := req.Values["target_type"]; hasTarget && !containsStr(r.Targets, target) {
				continue
			}
			opts = append(opts, huh.NewOption(r.Name, r.Name))
		}
		return w.pick(f, opts, f.Description)
	}
	switch f.Kind {
	case catalog.KindEnum:
		def := ""
		if f.Default != nil {
			def = fmt.Sprint(f.Default)
		}
		opts := []huh.Option[string]{}
		if !f.Required && f.Default == nil {
			opts = append(opts, huh.NewOption("(não definir)", ""))
		}
		for _, e := range f.Enum {
			if e == def {
				opts = append([]huh.Option[string]{huh.NewOption(e+" (padrão)", e)}, opts...)
				continue
			}
			opts = append(opts, huh.NewOption(e, e))
		}
		value, err := w.selectOne(f.Prompt, f.Description, opts, def)
		if err != nil || value == "" {
			return nil, err
		}
		return resource.ParseValue(f, value)

	case catalog.KindBoolean:
		value, _ := f.Default.(bool)
		if err := w.ask(huh.NewConfirm().Title(f.Prompt).Description(f.Description).
			Affirmative("Sim").Negative("Não").Value(&value)); err != nil {
			return nil, err
		}
		return value, nil

	case catalog.KindSecrets:
		// Segredos nunca no terminal: vão para o <recurso>.secrets.json.
		return nil, nil

	default:
		text := ""
		if f.Default != nil {
			text = fmt.Sprint(f.Default)
		}
		if v, ok := req.Values[f.Name]; ok && f.Suggest != "" {
			text = fmt.Sprint(v)
		}
		desc := f.Description
		switch f.Kind {
		case catalog.KindStringList:
			desc = strings.TrimSpace(desc + "\nSeparados por vírgula. Vazio = nenhum.")
		case catalog.KindStringMap:
			desc = strings.TrimSpace(desc + "\nchave=valor, separados por vírgula. Vazio = nenhuma.")
		}
		text, err := w.input(title, desc, text, func(s string) error { _, err := resource.ParseValue(f, s); return err })
		if err != nil {
			return nil, err
		}
		return resource.ParseValue(f, text)
	}
}

func containsStr(list []string, s string) bool {
	for _, x := range list {
		if x == s {
			return true
		}
	}
	return false
}
