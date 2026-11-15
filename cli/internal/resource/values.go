package resource

import (
	"fmt"
	"regexp"
	"sort"
	"strconv"
	"strings"

	"github.com/RodrigoPretes/falco/cli/internal/catalog"
	"github.com/RodrigoPretes/falco/cli/internal/secretsfile"
)

// ParseValue converte o texto digitado para o tipo do campo e valida pelo pattern do schema.
// Texto vazio em campo opcional devolve (nil, nil): o campo não é gravado.
//
//	string-list: "a, b, c"
//	string-map:  "chave=valor, outra=valor"
//	secrets:     "NOME-1, NOME-2=valor" (sem valor: o exemplo do arquivo de segredos, para o dev preencher)
func ParseValue(f catalog.Field, text string) (any, error) {
	text = strings.TrimSpace(text)
	if text == "" {
		if f.Required {
			return nil, fmt.Errorf("%s é obrigatório", f.Name)
		}
		return nil, nil
	}
	switch f.Kind {
	case catalog.KindBoolean:
		switch strings.ToLower(text) {
		case "true", "sim", "s", "yes", "y", "1":
			return true, nil
		case "false", "nao", "não", "n", "no", "0":
			return false, nil
		}
		return nil, fmt.Errorf("%s: use sim ou não", f.Name)
	case catalog.KindInteger:
		n, err := strconv.Atoi(text)
		if err != nil {
			return nil, fmt.Errorf("%s: número inteiro inválido", f.Name)
		}
		return n, nil
	case catalog.KindObjectList:
		return nil, fmt.Errorf("%s é uma lista de objetos: edite direto no JSON (veja o exemplo na documentação do tipo)", f.Name)
	case catalog.KindEnum, catalog.KindRole:
		for _, e := range f.Enum {
			if e == text {
				if f.EnumNumeric {
					return strconv.Atoi(text)
				}
				return text, nil
			}
		}
		return nil, fmt.Errorf("%s: valores aceitos: %s", f.Name, strings.Join(f.Enum, ", "))
	case catalog.KindStringList:
		var out []string
		for _, item := range splitList(text) {
			if err := match(f.ItemPattern, item, f.Name); err != nil {
				return nil, err
			}
			out = append(out, item)
		}
		return out, nil
	case catalog.KindSecrets:
		out := map[string]string{}
		for _, item := range splitList(text) {
			name, value, hasValue := strings.Cut(item, "=")
			name = strings.TrimSpace(name)
			if err := match(f.KeyPattern, name, f.Name+" (nome)"); err != nil {
				return nil, fmt.Errorf("%w — o Key Vault só aceita letras, números e hífen", err)
			}
			if !hasValue {
				value = secretsfile.ExampleValue
			}
			out[name] = strings.TrimSpace(value)
		}
		return out, nil
	case catalog.KindStringMap:
		out := map[string]string{}
		for _, item := range splitList(text) {
			k, val, ok := strings.Cut(item, "=")
			if !ok || strings.TrimSpace(k) == "" {
				return nil, fmt.Errorf("%s: use chave=valor", f.Name)
			}
			k = strings.TrimSpace(k)
			if err := match(f.KeyPattern, k, f.Name+" (chave)"); err != nil {
				return nil, err
			}
			out[k] = strings.TrimSpace(val)
		}
		return out, nil
	default:
		if err := match(f.Pattern, text, f.Name); err != nil {
			return nil, err
		}
		return text, nil
	}
}

func splitList(text string) []string {
	var out []string
	for _, item := range strings.Split(text, ",") {
		if item = strings.TrimSpace(item); item != "" {
			out = append(out, item)
		}
	}
	return out
}

func match(pattern, value, field string) error {
	if pattern == "" {
		return nil
	}
	re, err := regexp.Compile(pattern)
	if err != nil {
		return nil // pattern não suportado pelo Go: a validação do schema pega depois
	}
	if !re.MatchString(value) {
		return fmt.Errorf("%s: '%s' não segue o formato %s", field, value, pattern)
	}
	return nil
}

// ApplySet aplica um "--set chave=valor" sobre values. Para objetos dá para setar uma entrada:
// --set secrets.DB-PASSWORD=valor, --set tags.time=credito.
func ApplySet(t catalog.ResourceType, values map[string]any, expr string) error {
	key, text, ok := strings.Cut(expr, "=")
	if !ok {
		return fmt.Errorf("--set %q: use chave=valor", expr)
	}
	fieldName, sub, hasSub := strings.Cut(key, ".")
	f, ok := t.Field(fieldName)
	if !ok || f.IsContext() || f.Name == catalog.FieldName {
		return fmt.Errorf("--set %q: %s não é um parâmetro configurável de %s (aceitos: %s)",
			expr, fieldName, t.Name, strings.Join(Configurable(t), ", "))
	}
	if hasSub {
		if f.Kind != catalog.KindSecrets && f.Kind != catalog.KindStringMap {
			return fmt.Errorf("--set %q: %s não é um objeto", expr, fieldName)
		}
		parsed, err := ParseValue(f, sub+"="+text)
		if err != nil {
			return err
		}
		current, _ := values[fieldName].(map[string]string)
		if current == nil {
			current = map[string]string{}
		}
		for k, v := range parsed.(map[string]string) {
			current[k] = v
		}
		values[fieldName] = current
		return nil
	}
	parsed, err := ParseValue(f, text)
	if err != nil {
		return err
	}
	if parsed == nil {
		delete(values, fieldName)
	} else {
		values[fieldName] = parsed
	}
	return nil
}

// Configurable lista os parâmetros que o dev pode informar (fora solution/environment/name).
func Configurable(t catalog.ResourceType) []string {
	var out []string
	for _, f := range t.Fields {
		if !f.IsContext() && f.Name != catalog.FieldName {
			out = append(out, f.Name)
		}
	}
	return out
}

// MissingRequired lista os parâmetros obrigatórios (fora os de contexto) sem valor.
func MissingRequired(t catalog.ResourceType, name string, values map[string]any) []string {
	var out []string
	for _, f := range t.Fields {
		if !f.Required || f.IsContext() {
			continue
		}
		if f.Name == catalog.FieldName {
			if name == "" {
				out = append(out, f.Name)
			}
			continue
		}
		if _, ok := values[f.Name]; !ok {
			out = append(out, f.Name)
		}
	}
	sort.Strings(out)
	return out
}
