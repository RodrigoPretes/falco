// Package resource monta, grava e valida os JSONs de recurso no repositório da superintendência.
package resource

import (
	"bytes"
	"encoding/json"
	"fmt"
	"path"
	"path/filepath"
	"regexp"
	"sort"
	"strings"

	"github.com/RodrigoPretes/falco/cli/internal/catalog"
)

// Environments são os ambientes do Falco, na ordem de exibição.
var Environments = []string{"hml", "prd"}

// EnvironmentLabel é o nome de exibição do ambiente.
func EnvironmentLabel(env string) string {
	switch env {
	case "hml":
		return "Homologação (hml)"
	case "prd":
		return "Produção (prd)"
	}
	return env
}

// Context é onde o recurso vai morar.
type Context struct {
	Superintendencia string
	Solution         string
	Environment      string
	Region           string // região dos recursos (o RG da solution tem região fixa, ver config/regions.json)
}

// ResourceGroup é o nome do resource group da solution no ambiente (convenção do modules/solution).
func (c Context) ResourceGroup() string {
	return fmt.Sprintf("rg-%s-%s-%s", c.Superintendencia, c.Solution, c.Environment)
}

// KV é um par chave/valor de OrderedMap.
type KV struct {
	Key   string
	Value any
}

// OrderedMap é um objeto JSON que preserva a ordem das chaves (a ordem do schema, legível no PR).
type OrderedMap []KV

// MarshalJSON implementa json.Marshaler.
func (m OrderedMap) MarshalJSON() ([]byte, error) {
	var buf bytes.Buffer
	buf.WriteByte('{')
	for i, kv := range m {
		if i > 0 {
			buf.WriteByte(',')
		}
		k, err := marshal(kv.Key)
		if err != nil {
			return nil, err
		}
		v, err := marshal(kv.Value)
		if err != nil {
			return nil, err
		}
		buf.Write(k)
		buf.WriteByte(':')
		buf.Write(v)
	}
	buf.WriteByte('}')
	return buf.Bytes(), nil
}

func marshal(v any) ([]byte, error) {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(v); err != nil {
		return nil, err
	}
	return bytes.TrimRight(buf.Bytes(), "\n"), nil
}

// Encode serializa com indentação de 2 espaços e quebra de linha no final.
func Encode(v any) ([]byte, error) {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	enc.SetIndent("", "  ")
	if err := enc.Encode(v); err != nil {
		return nil, err
	}
	return buf.Bytes(), nil
}

// FilePath é o caminho (relativo à raiz do repo) do JSON: <solution>/<env>/<tipo>/<nome>.json.
// Para o tipo "solution" o nome do arquivo é o da solution.
func FilePath(ctx Context, typeName, name string) string {
	if typeName == "solution" {
		name = ctx.Solution
	}
	return path.Join(ctx.Solution, ctx.Environment, typeName, name+".json")
}

// SolutionFilePath é o caminho do JSON da solution no ambiente.
func SolutionFilePath(ctx Context) string {
	return FilePath(ctx, "solution", ctx.Solution)
}

// Build monta o documento do recurso. values tem os parâmetros já convertidos (sem solution/environment/name).
func Build(t catalog.ResourceType, ctx Context, name string, values map[string]any) OrderedMap {
	params := OrderedMap{}
	for _, f := range t.Fields {
		switch {
		case f.Name == catalog.FieldSolution:
			params = append(params, KV{f.Name, ctx.Solution})
		case f.Name == catalog.FieldEnvironment:
			params = append(params, KV{f.Name, ctx.Environment})
		case f.Name == catalog.FieldName:
			params = append(params, KV{f.Name, name})
		case f.Kind == catalog.KindRegion:
			params = append(params, KV{f.Name, ctx.Region})
		default:
			if v, ok := values[f.Name]; ok {
				params = append(params, KV{f.Name, v})
			}
		}
	}
	return OrderedMap{
		{"falco", OrderedMap{{"resource", t.Name}, {"schemaVersion", t.SchemaVersion}}},
		{"parameters", params},
	}
}

var suggestVar = regexp.MustCompile(`\{([a-z_]+)\}`)

// Suggest aplica um x-falco-suggest (ex.: kv-{superintendencia}-{solution}-{environment}) e, se o resultado não
// casar com o pattern do campo (ex.: limite de 24 do Key Vault), encurta até casar.
func Suggest(f catalog.Field, ctx Context) string {
	if f.Suggest == "" {
		return ""
	}
	out := suggestVar.ReplaceAllStringFunc(f.Suggest, func(m string) string {
		switch m[1 : len(m)-1] {
		case "superintendencia":
			return ctx.Superintendencia
		case "solution":
			return ctx.Solution
		case "environment":
			return ctx.Environment
		}
		return m
	})
	if f.Pattern == "" {
		return out
	}
	re, err := regexp.Compile(f.Pattern)
	if err != nil || re.MatchString(out) {
		return out
	}
	// Encurta tirando caracteres do meio, preservando o sufixo do ambiente (diferencia hml/prd). Nomes só
	// alfanuméricos (storage account, container registry): tira os hífens e o sufixo vira o próprio ambiente.
	stripped := strings.ReplaceAll(out, "-", "")
	for _, try := range []struct{ name, suffix string }{
		{out, "-" + ctx.Environment},
		{stripped, ctx.Environment},
	} {
		if strings.HasSuffix(try.name, try.suffix) {
			if c, ok := shorten(re, try.name, try.suffix); ok {
				return c
			}
		}
	}
	// Sem sufixo de ambiente na sugestão: só encurta.
	if c, ok := shorten(re, out, "\x00"); ok {
		return c
	}
	return out
}

func shorten(re *regexp.Regexp, out, suffix string) (string, bool) {
	if re.MatchString(out) {
		return out, true
	}
	base := strings.TrimSuffix(out, suffix)
	for len(base) > 1 {
		base = strings.TrimRight(base[:len(base)-1], "-")
		candidate := base + suffix
		if !strings.HasSuffix(out, suffix) {
			candidate = base
		}
		if re.MatchString(candidate) {
			return candidate, true
		}
	}
	return "", false
}

// Defaults devolve os valores default (do schema) dos campos opcionais que não são de contexto.
func Defaults(t catalog.ResourceType) map[string]any {
	out := map[string]any{}
	for _, f := range t.Fields {
		if f.IsContext() || f.Name == catalog.FieldName || f.Default == nil {
			continue
		}
		out[f.Name] = f.Default
	}
	return out
}

// ExistingNames lista os nomes dos recursos de um tipo já declarados na solution/ambiente (para campos ref).
func ExistingNames(root string, ctx Context, typeName string) ([]string, error) {
	matches, err := filepath.Glob(filepath.Join(root, ctx.Solution, ctx.Environment, typeName, "*.json"))
	if err != nil {
		return nil, err
	}
	var out []string
	for _, m := range matches {
		base := filepath.Base(m)
		if strings.HasSuffix(base, ".secrets.json") {
			continue
		}
		out = append(out, strings.TrimSuffix(base, ".json"))
	}
	sort.Strings(out)
	return out, nil
}

// PruneInapplicable remove os valores de campos que não valem para os demais (x-falco-when).
func PruneInapplicable(t catalog.ResourceType, values map[string]any) {
	for _, f := range t.Fields {
		if !f.Applies(values) {
			delete(values, f.Name)
		}
	}
}
