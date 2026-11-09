// Package wizard é o modo interativo da CLI: solution → ambiente → tipo → perguntas do tipo.
// As perguntas de cada tipo vêm do schema (x-falco-prompt, enum, default, description).
package wizard

import (
	"errors"
	"fmt"
	"io"
	"os"
	"sort"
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
	Root        string
	Sup         string // nome técnico (credito)
	SupDisplay  string // nome de exibição (Crédito)
	Types       []catalog.ResourceType
	Accessible  bool // modo texto puro (leitores de tela, terminais sem suporte, testes)
	solutionTyp catalog.ResourceType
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

// Run conduz as perguntas e devolve o pedido (ainda sem gravar nada).
func (w *Wizard) Run() (resource.Request, error) {
	var req resource.Request
	solType, ok := catalog.FindType(w.Types, "solution")
	if !ok {
		return req, errors.New("schema do tipo solution não encontrado")
	}
	w.solutionTyp = solType
	req.SolutionType = solType
	req.Ctx.Superintendencia = w.Sup

	fmt.Printf("Falco · superintendência %s\n\n", w.SupDisplay)

	// 1. Solution
	solutions, err := repo.Solutions(w.Root)
	if err != nil {
		return req, err
	}
	choice := newSolution
	if len(solutions) > 0 {
		choice = solutions[0]
		opts := []huh.Option[string]{}
		for _, s := range solutions {
			opts = append(opts, huh.NewOption(s, s))
		}
		opts = append(opts, huh.NewOption("+ nova solution", newSolution))
		if err := w.ask(huh.NewSelect[string]().
			Title("Solution").
			Description("Projeto da superintendência onde o recurso vai ficar (vira o resource group).").
			Options(opts...).Value(&choice)); err != nil {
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
	env := resource.Environments[0]
	envOpts := []huh.Option[string]{}
	for _, e := range resource.Environments {
		envOpts = append(envOpts, huh.NewOption(resource.EnvironmentLabel(e), e))
	}
	if err := w.ask(huh.NewSelect[string]().Title("Ambiente").Options(envOpts...).Value(&env)); err != nil {
		return req, err
	}
	req.Ctx.Environment = env
	solMissing := !repo.Exists(w.Root, resource.SolutionFilePath(req.Ctx))

	// 3. Tipo de recurso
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
	typeName := typeOpts[0].Value
	desc := ""
	if solMissing {
		desc = fmt.Sprintf("A solution %s ainda não existe em %s: o JSON dela (resource group %s) será criado junto.",
			req.Ctx.Solution, env, req.Ctx.ResourceGroup())
	}
	if err := w.ask(huh.NewSelect[string]().Title("Tipo de recurso").Description(desc).Options(typeOpts...).Value(&typeName)); err != nil {
		return req, err
	}
	req.Type, _ = catalog.FindType(w.Types, typeName)

	// 4. Nome do recurso
	if f, ok := req.Type.Field(catalog.FieldName); ok {
		name, err := w.input(f.Prompt, f.Description, resource.Suggest(f, req.Ctx),
			func(s string) error { _, err := resource.ParseValue(f, s); return err })
		if err != nil {
			return req, err
		}
		req.Name = name
	}

	// 5. Parâmetros do tipo
	req.Values = map[string]any{}
	for _, f := range req.Type.Fields {
		if f.IsContext() || f.Name == catalog.FieldName {
			continue
		}
		v, err := w.askField(f)
		if err != nil {
			return req, err
		}
		if v != nil {
			req.Values[f.Name] = v
		}
	}

	// 6. Confirmação
	files, err := resource.Plan(w.Root, req)
	if err != nil {
		return req, err
	}
	var paths []string
	for _, f := range files {
		paths = append(paths, "  "+f.Path)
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

func (w *Wizard) askField(f catalog.Field) (any, error) {
	title := f.Prompt
	if !f.Required {
		title += " (opcional)"
	}
	switch f.Kind {
	case catalog.KindEnum:
		value := ""
		if f.Default != nil {
			value = fmt.Sprint(f.Default)
		} else if f.Required && len(f.Enum) > 0 {
			value = f.Enum[0]
		}
		opts := []huh.Option[string]{}
		if !f.Required && f.Default == nil {
			opts = append(opts, huh.NewOption("(não definir)", ""))
		}
		for _, e := range f.Enum {
			label := e
			if fmt.Sprint(f.Default) == e {
				label += " (padrão)"
			}
			opts = append(opts, huh.NewOption(label, e))
		}
		if err := w.ask(huh.NewSelect[string]().Title(f.Prompt).Description(f.Description).Options(opts...).Value(&value)); err != nil {
			return nil, err
		}
		if value == "" {
			return nil, nil
		}
		return value, nil

	case catalog.KindBoolean:
		value, _ := f.Default.(bool)
		if err := w.ask(huh.NewConfirm().Title(f.Prompt).Description(f.Description).
			Affirmative("Sim").Negative("Não").Value(&value)); err != nil {
			return nil, err
		}
		return value, nil

	case catalog.KindSecrets:
		text, err := w.input(title,
			"Nomes separados por vírgula (ex.: DB-PASSWORD, API-KEY). Só letras, números e hífen.\n"+
				"Os valores ficam como "+resource.Placeholder+": preencha no arquivo e depois rode falco encrypt.",
			"", func(s string) error { _, err := resource.ParseValue(f, s); return err })
		if err != nil {
			return nil, err
		}
		return resource.ParseValue(f, text)

	default:
		text := ""
		if f.Default != nil {
			text = fmt.Sprint(f.Default)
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

// SecretNames devolve os nomes dos segredos de um pedido (para os próximos passos).
func SecretNames(req resource.Request) []string {
	var out []string
	if m, ok := req.Values["secrets"].(map[string]string); ok {
		for k := range m {
			out = append(out, k)
		}
	}
	sort.Strings(out)
	return out
}
