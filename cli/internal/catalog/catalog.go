// Package catalog lê o que o Falco oferece: tipos de recurso (schemas) e superintendências (configs de onboarding).
// Os schemas são a fonte da verdade: um tipo novo no Falco aparece na CLI sem mudar código.
package catalog

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io/fs"
	"path"
	"sort"
	"strings"
)

// Superintendencia é a parte pública de config/superintendencias/<sup>.json.
type Superintendencia struct {
	Name             string `json:"name"`
	DisplayName      string `json:"display_name"`
	GithubRepository string `json:"github_repository"`
	SopsKeyURL       string `json:"sops_key_url"`
}

// Owner devolve o dono do repositório no GitHub (ex.: RodrigoPretes).
func (s Superintendencia) Owner() string {
	owner, _, _ := strings.Cut(s.GithubRepository, "/")
	return owner
}

// LoadSuperintendencias lê todos os configs (ordenados por nome).
func LoadSuperintendencias(fsys fs.FS) ([]Superintendencia, error) {
	files, err := fs.Glob(fsys, "config/superintendencias/*.json")
	if err != nil {
		return nil, err
	}
	var out []Superintendencia
	for _, f := range files {
		raw, err := fs.ReadFile(fsys, f)
		if err != nil {
			return nil, err
		}
		var s Superintendencia
		if err := json.Unmarshal(raw, &s); err != nil {
			return nil, fmt.Errorf("%s: %w", f, err)
		}
		if s.Name == "" {
			s.Name = strings.TrimSuffix(path.Base(f), ".json")
		}
		if s.DisplayName == "" {
			s.DisplayName = s.Name
		}
		out = append(out, s)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Name < out[j].Name })
	return out, nil
}

// FindSuperintendencia procura pelo nome.
func FindSuperintendencia(all []Superintendencia, name string) (Superintendencia, bool) {
	for _, s := range all {
		if s.Name == name {
			return s, true
		}
	}
	return Superintendencia{}, false
}

// Kind é como a CLI pergunta e grava um campo.
type Kind string

const (
	KindString     Kind = "string"
	KindBoolean    Kind = "boolean"
	KindInteger    Kind = "integer"
	KindEnum       Kind = "enum"
	KindSecrets    Kind = "secrets"     // objeto nome -> valor criptografado (x-falco-kind: secrets)
	KindStringList Kind = "string-list" // array de strings
	KindStringMap  Kind = "string-map"  // objeto com valores string (ex.: tags)
	KindRegion     Kind = "region"      // região do recurso (x-falco-kind: region): vem do passo "Região" da CLI
	KindSubnet     Kind = "subnet"      // chave de config/networks.json (x-falco-kind: subnet + x-falco-subnet-purpose)
	KindDomain     Kind = "domain"      // domínio wildcard de config/domains.json (x-falco-kind: domain)
	KindRef        Kind = "ref"         // nome de outro recurso da mesma solution/ambiente (x-falco-kind: ref)
	KindRole       Kind = "role"        // role de config/roles.json (x-falco-kind: role; enum igual ao config)
	KindObjectList Kind = "object-list" // array de objetos (ex.: regras de NSG): não é perguntado, o dev edita o JSON
)

// Campos preenchidos pela CLI a partir do contexto (não são perguntados).
const (
	FieldSolution    = "solution"
	FieldEnvironment = "environment"
	FieldName        = "name"
)

// Field é um parâmetro de um tipo de recurso (uma chave de "parameters" no JSON).
type Field struct {
	Name        string
	Kind        Kind
	Prompt      string // x-falco-prompt (ou o nome do campo)
	Description string
	Required    bool
	Enum        []string
	EnumNumeric bool // enum de números (ex.: capacity 1/2/4): a CLI grava como número
	Default     any
	Pattern     string // para string
	ItemPattern string // para string-list
	KeyPattern  string // para secrets / string-map (propertyNames.pattern)
	Suggest     string // x-falco-suggest, ex.: kv-{superintendencia}-{solution}-{environment}
	Ask         bool   // x-falco-ask: pergunta mesmo sendo opcional (por padrão só os obrigatórios são perguntados)

	SubnetPurpose string              // x-falco-subnet-purpose (KindSubnet)
	Ref           string              // x-falco-ref: tipo referenciado (KindRef)
	RefFrom       string              // x-falco-ref-from: campo que diz o tipo referenciado (KindRef dinâmico)
	RefLookup     bool                // x-falco-ref-lookup: o Terraform lê o recurso no plan → precisa já existir na main
	RefSameRegion bool                // x-falco-ref-same-location: o recurso referenciado precisa estar na mesma região
	When          map[string][]string // x-falco-when: só pergunta se os campos citados tiverem um dos valores
}

// RefType devolve o tipo referenciado por um campo ref, olhando os valores já preenchidos (x-falco-ref-from).
func (f Field) RefType(values map[string]any) string {
	if f.Ref != "" {
		return f.Ref
	}
	if v, ok := values[f.RefFrom]; ok {
		return fmt.Sprint(v)
	}
	return ""
}

// Applies diz se o campo vale para os valores já preenchidos (x-falco-when).
func (f Field) Applies(values map[string]any) bool {
	for field, accepted := range f.When {
		v, ok := values[field]
		if !ok || !containsString(accepted, fmt.Sprint(v)) {
			return false
		}
	}
	return true
}

// DefaultOrder é a camada de um tipo sem x-falco-order.
const DefaultOrder = 50

// IsContext diz se o campo é preenchido pelo contexto (solution/environment/região).
func (f Field) IsContext() bool {
	return f.Name == FieldSolution || f.Name == FieldEnvironment || f.Kind == KindRegion
}

// Asked diz se a CLI pergunta o campo no modo interativo: obrigatórios e x-falco-ask (fora os de contexto e o nome).
// Os demais são gravados com o default do schema e o dev edita no arquivo se quiser.
func (f Field) Asked() bool {
	return !f.IsContext() && f.Name != FieldName && f.Kind != KindObjectList && (f.Required || f.Ask)
}

// SecretsField devolve o campo de segredos do tipo (x-falco-kind: secrets), se houver.
func (t ResourceType) SecretsField() (Field, bool) {
	for _, f := range t.Fields {
		if f.Kind == KindSecrets {
			return f, true
		}
	}
	return Field{}, false
}

// ResourceType é um tipo de recurso do Falco (schemas/<tipo>.schema.json + stacks/<tipo>).
type ResourceType struct {
	Name          string
	Title         string
	Description   string
	SchemaVersion int
	Order         int     // x-falco-order: camada de processamento na pipeline (solution 0 … roleassignment 90)
	Fields        []Field // na ordem do schema
	Schema        []byte  // schema bruto (validação)
}

// HasName diz se o tipo tem o campo "name" (todos menos "solution").
func (t ResourceType) HasName() bool {
	_, ok := t.Field(FieldName)
	return ok
}

// Field procura um campo pelo nome.
func (t ResourceType) Field(name string) (Field, bool) {
	for _, f := range t.Fields {
		if f.Name == name {
			return f, true
		}
	}
	return Field{}, false
}

// Label é o texto mostrado no menu de tipos.
func (t ResourceType) Label() string {
	title := strings.TrimPrefix(t.Title, "Falco — ")
	if title == "" || title == t.Name {
		return t.Name
	}
	return fmt.Sprintf("%s — %s", t.Name, title)
}

// LoadTypes lê schemas/*.schema.json. "solution" vem primeiro; os demais em ordem alfabética.
func LoadTypes(fsys fs.FS) ([]ResourceType, error) {
	files, err := fs.Glob(fsys, "schemas/*.schema.json")
	if err != nil {
		return nil, err
	}
	var out []ResourceType
	for _, f := range files {
		raw, err := fs.ReadFile(fsys, f)
		if err != nil {
			return nil, err
		}
		t, err := ParseType(strings.TrimSuffix(path.Base(f), ".schema.json"), raw)
		if err != nil {
			return nil, fmt.Errorf("%s: %w", f, err)
		}
		out = append(out, t)
	}
	sort.SliceStable(out, func(i, j int) bool {
		if (out[i].Name == "solution") != (out[j].Name == "solution") {
			return out[i].Name == "solution"
		}
		return out[i].Name < out[j].Name
	})
	return out, nil
}

// FindType procura um tipo pelo nome.
func FindType(all []ResourceType, name string) (ResourceType, bool) {
	for _, t := range all {
		if t.Name == name {
			return t, true
		}
	}
	return ResourceType{}, false
}

type jsonSchema struct {
	Order       *int                       `json:"x-falco-order"`
	SubnetUse   string                     `json:"x-falco-subnet-purpose"`
	Ref         string                     `json:"x-falco-ref"`
	RefFrom     string                     `json:"x-falco-ref-from"`
	RefLookup   bool                       `json:"x-falco-ref-lookup"`
	RefSameLoc  bool                       `json:"x-falco-ref-same-location"`
	When        map[string]json.RawMessage `json:"x-falco-when"`
	Title       string                     `json:"title"`
	Description string                     `json:"description"`
	Type        string                     `json:"type"`
	Enum        []any                      `json:"enum"`
	Const       any                        `json:"const"`
	Default     any                        `json:"default"`
	Pattern     string                     `json:"pattern"`
	Required    []string                   `json:"required"`
	Properties  map[string]json.RawMessage `json:"properties"`
	Items       *jsonSchema                `json:"items"`
	PropNames   *jsonSchema                `json:"propertyNames"`
	Prompt      string                     `json:"x-falco-prompt"`
	Suggest     string                     `json:"x-falco-suggest"`
	FalcoKind   string                     `json:"x-falco-kind"`
	FalcoAsk    bool                       `json:"x-falco-ask"`
}

// ParseType interpreta um schema do Falco.
func ParseType(name string, raw []byte) (ResourceType, error) {
	var root jsonSchema
	if err := json.Unmarshal(raw, &root); err != nil {
		return ResourceType{}, err
	}
	t := ResourceType{Name: name, Title: root.Title, Description: root.Description, Schema: raw, SchemaVersion: 1, Order: DefaultOrder}
	if root.Order != nil {
		t.Order = *root.Order
	}

	if fRaw, ok := root.Properties["falco"]; ok {
		var falco jsonSchema
		if err := json.Unmarshal(fRaw, &falco); err != nil {
			return t, err
		}
		if vRaw, ok := falco.Properties["schemaVersion"]; ok {
			var v jsonSchema
			if err := json.Unmarshal(vRaw, &v); err == nil {
				if n, ok := v.Const.(float64); ok {
					t.SchemaVersion = int(n)
				}
			}
		}
	}

	pRaw, ok := root.Properties["parameters"]
	if !ok {
		return t, fmt.Errorf("schema sem properties.parameters")
	}
	var params jsonSchema
	if err := json.Unmarshal(pRaw, &params); err != nil {
		return t, err
	}
	order, err := propertyOrder(pRaw)
	if err != nil {
		return t, err
	}
	required := map[string]bool{}
	for _, r := range params.Required {
		required[r] = true
	}
	for _, key := range order {
		var p jsonSchema
		if err := json.Unmarshal(params.Properties[key], &p); err != nil {
			return t, fmt.Errorf("parameters.%s: %w", key, err)
		}
		f := Field{
			Name:        key,
			Prompt:      p.Prompt,
			Description: p.Description,
			Required:    required[key],
			Default:     p.Default,
			Pattern:     p.Pattern,
			Suggest:     p.Suggest,
			Ask:         p.FalcoAsk,

			SubnetPurpose: p.SubnetUse,
			Ref:           p.Ref,
			RefFrom:       p.RefFrom,
			RefLookup:     p.RefLookup,
			RefSameRegion: p.RefSameLoc,
		}
		if len(p.When) > 0 {
			f.When = map[string][]string{}
			for k, v := range p.When {
				var one string
				var many []string
				switch {
				case json.Unmarshal(v, &one) == nil:
					f.When[k] = []string{one}
				case json.Unmarshal(v, &many) == nil:
					f.When[k] = many
				default:
					return t, fmt.Errorf("parameters.%s: x-falco-when.%s deve ser texto ou lista", key, k)
				}
			}
		}
		if f.Default == nil && p.Const != nil {
			f.Default = p.Const
		}
		if f.Prompt == "" {
			f.Prompt = key
		}
		switch {
		case p.FalcoKind == "subnet":
			f.Kind = KindSubnet
			if !containsString(SubnetPurposes, p.SubnetUse) {
				return t, fmt.Errorf("parameters.%s: x-falco-subnet-purpose %q inválido (%v)", key, p.SubnetUse, SubnetPurposes)
			}
		case p.FalcoKind == "domain":
			f.Kind = KindDomain
		case p.FalcoKind == "ref":
			f.Kind = KindRef
			if (p.Ref == "") == (p.RefFrom == "") {
				return t, fmt.Errorf("parameters.%s: ref precisa de x-falco-ref OU x-falco-ref-from", key)
			}
		case p.FalcoKind == "role":
			f.Kind = KindRole
			for _, e := range p.Enum {
				f.Enum = append(f.Enum, fmt.Sprint(e))
			}
		case p.FalcoKind == "region":
			f.Kind = KindRegion
			for _, e := range p.Enum {
				f.Enum = append(f.Enum, fmt.Sprint(e))
			}
		case len(p.Enum) > 0:
			f.Kind = KindEnum
			f.EnumNumeric = true
			for _, e := range p.Enum {
				if _, isNum := e.(float64); !isNum {
					f.EnumNumeric = false
				}
				f.Enum = append(f.Enum, fmt.Sprint(e))
			}
		case p.FalcoKind == "secrets":
			f.Kind = KindSecrets
			if p.PropNames != nil {
				f.KeyPattern = p.PropNames.Pattern
			}
		case p.Type == "boolean":
			f.Kind = KindBoolean
		case p.Type == "integer":
			f.Kind = KindInteger
		case p.Type == "array" && p.Items != nil && p.Items.Type == "object":
			f.Kind = KindObjectList
		case p.Type == "array":
			f.Kind = KindStringList
			if p.Items != nil {
				f.ItemPattern = p.Items.Pattern
			}
		case p.Type == "object":
			f.Kind = KindStringMap
			if p.PropNames != nil {
				f.KeyPattern = p.PropNames.Pattern
			}
		default:
			f.Kind = KindString
		}
		t.Fields = append(t.Fields, f)
	}
	return t, nil
}

// propertyOrder devolve as chaves de "properties" na ordem em que aparecem no schema
// (encoding/json perde a ordem ao decodificar em map).
func propertyOrder(obj json.RawMessage) ([]string, error) {
	dec := json.NewDecoder(bytes.NewReader(obj))
	if _, err := dec.Token(); err != nil { // {
		return nil, err
	}
	for dec.More() {
		tok, err := dec.Token()
		if err != nil {
			return nil, err
		}
		key, _ := tok.(string)
		if key != "properties" {
			var skip json.RawMessage
			if err := dec.Decode(&skip); err != nil {
				return nil, err
			}
			continue
		}
		if _, err := dec.Token(); err != nil { // {
			return nil, err
		}
		var keys []string
		for dec.More() {
			tok, err := dec.Token()
			if err != nil {
				return nil, err
			}
			keys = append(keys, tok.(string))
			var skip json.RawMessage
			if err := dec.Decode(&skip); err != nil {
				return nil, err
			}
		}
		return keys, nil
	}
	return nil, nil
}
