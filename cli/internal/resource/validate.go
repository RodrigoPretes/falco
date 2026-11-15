package resource

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"sort"
	"strings"

	"github.com/santhosh-tekuri/jsonschema/v6"

	"github.com/RodrigoPretes/falco/cli/internal/catalog"
	"github.com/RodrigoPretes/falco/cli/internal/secretsfile"
)

// PathRE é a convenção de caminho (igual ao PATH_RE do scripts/falco-run.sh).
var PathRE = regexp.MustCompile(`^([a-z0-9-]+)/(hml|prd)/([a-z0-9-]+)/([A-Za-z0-9-]+)\.json$`)

// Problem é uma falha de validação de um arquivo.
type Problem struct {
	File string
	Msg  string
}

func (p Problem) String() string { return p.File + ": " + p.Msg }

// Validator valida arquivos de recurso contra os schemas embutidos.
type Validator struct {
	Root             string // raiz do repositório da superintendência
	Superintendencia *catalog.Superintendencia
	Types            []catalog.ResourceType
	Networks         *catalog.Networks // nil = não confere subnets
	Domains          catalog.Domains   // nil = não confere domínios
	Roles            catalog.Roles     // nil = não confere roles
	compiled         map[string]*jsonschema.Schema
}

// ResourceFiles lista os arquivos de recurso do repositório: tudo dentro de pastas da raiz que não começam com
// ".", exceto .gitkeep e os <recurso>.secrets.json (texto puro, fora do Git).
func ResourceFiles(root string) ([]string, error) {
	var out []string
	entries, err := os.ReadDir(root)
	if err != nil {
		return nil, err
	}
	for _, e := range entries {
		if !e.IsDir() || strings.HasPrefix(e.Name(), ".") {
			continue
		}
		err := filepath.WalkDir(filepath.Join(root, e.Name()), func(p string, d fs.DirEntry, err error) error {
			if err != nil {
				return err
			}
			if d.IsDir() || d.Name() == ".gitkeep" || secretsfile.IsSecretsFile(d.Name()) {
				return nil
			}
			rel, err := filepath.Rel(root, p)
			if err != nil {
				return err
			}
			out = append(out, filepath.ToSlash(rel))
			return nil
		})
		if err != nil {
			return nil, err
		}
	}
	sort.Strings(out)
	return out, nil
}

func (v *Validator) schema(t catalog.ResourceType) (*jsonschema.Schema, error) {
	if s, ok := v.compiled[t.Name]; ok {
		return s, nil
	}
	doc, err := jsonschema.UnmarshalJSON(bytes.NewReader(t.Schema))
	if err != nil {
		return nil, err
	}
	url := "https://falco.local/schemas/" + t.Name + ".schema.json"
	c := jsonschema.NewCompiler()
	if err := c.AddResource(url, doc); err != nil {
		return nil, err
	}
	s, err := c.Compile(url)
	if err != nil {
		return nil, err
	}
	if v.compiled == nil {
		v.compiled = map[string]*jsonschema.Schema{}
	}
	v.compiled[t.Name] = s
	return s, nil
}

// ValidateFile valida um arquivo (caminho relativo à raiz). Mesmas regras do `falco-run.sh validate`, mais:
// placeholder não preenchido e chave SOPS de outra superintendência.
func (v *Validator) ValidateFile(rel string) []Problem {
	var probs []Problem
	fail := func(format string, a ...any) { probs = append(probs, Problem{rel, fmt.Sprintf(format, a...)}) }

	m := PathRE.FindStringSubmatch(rel)
	if m == nil {
		fail("caminho fora da convenção <solution>/<hml|prd>/<tipo>/<nome>.json")
		return probs
	}
	solution, env, typeName, name := m[1], m[2], m[3], m[4]
	t, ok := catalog.FindType(v.Types, typeName)
	if !ok {
		fail("tipo de recurso '%s' não existe no Falco", typeName)
		return probs
	}
	raw, err := os.ReadFile(filepath.Join(v.Root, rel))
	if err != nil {
		fail("%v", err)
		return probs
	}
	var doc map[string]any
	if err := json.Unmarshal(raw, &doc); err != nil {
		fail("JSON inválido: %v", err)
		return probs
	}
	sch, err := v.schema(t)
	if err != nil {
		fail("schema %s inválido: %v", typeName, err)
		return probs
	}
	inst, err := jsonschema.UnmarshalJSON(bytes.NewReader(raw))
	if err == nil {
		if err := sch.Validate(inst); err != nil {
			fail("não respeita o schema %s.schema.json:\n%v", typeName, err)
		}
	}

	params, _ := doc["parameters"].(map[string]any)
	falco, _ := doc["falco"].(map[string]any)
	if params["solution"] != solution || params["environment"] != env || falco["resource"] != typeName {
		fail("solution/environment/resource do JSON não batem com o caminho")
	}
	if typeName == "solution" && name != solution {
		fail("o arquivo de solution deve se chamar %s.json", solution)
	}
	if typeName != "solution" && params["name"] != name {
		fail("parameters.name deve ser igual ao nome do arquivo (%s)", name)
	}
	if typeName != "solution" {
		sol := SolutionFilePath(Context{Solution: solution, Environment: env})
		if _, err := os.Stat(filepath.Join(v.Root, sol)); err != nil {
			fail("falta %s (a solution precisa existir no ambiente)", sol)
		}
	}

	for _, msg := range v.catalogProblems(t, solution, env, params) {
		fail("%s", msg)
	}

	secrets, _ := params["secrets"].(map[string]any)
	if len(secrets) == 0 {
		return probs
	}
	if pending := PendingSecrets(secrets); len(pending) > 0 {
		fail("segredos sem valor (%s): preencha antes de criptografar", strings.Join(pending, ", "))
	}
	sopsMeta, hasSops := doc["sops"].(map[string]any)
	if !hasSops || !allEncrypted(secrets) {
		sup := "<superintendencia>"
		if v.Superintendencia != nil {
			sup = v.Superintendencia.Name
		}
		fail("há segredos sem criptografia. Rode 'falco encrypt --%s %s' antes de commitar.", sup, rel)
		return probs
	}
	if v.Superintendencia != nil && v.Superintendencia.SopsKeyURL != "" {
		want := KeyName(v.Superintendencia.SopsKeyURL)
		if got := sopsKeyNames(sopsMeta); len(got) > 0 && !contains(got, want) {
			fail("criptografado com a chave %s, mas a pipeline de %s só descriptografa com a chave %s",
				strings.Join(got, ","), v.Superintendencia.Name, want)
		}
	}
	return probs
}

// PendingSecrets devolve os nomes dos segredos ainda com o valor de exemplo ou vazios (ordenados).
func PendingSecrets(secrets map[string]any) []string {
	var out []string
	for k, val := range secrets {
		s, _ := val.(string)
		if strings.TrimSpace(s) == "" || s == secretsfile.ExampleValue || s == "PREENCHA" {
			out = append(out, k)
		}
	}
	sort.Strings(out)
	return out
}

// SecretsFiles lista os <recurso>.secrets.json do repositório (segredos em texto puro aguardando o falco encrypt).
func SecretsFiles(root string) ([]string, error) {
	var out []string
	entries, err := os.ReadDir(root)
	if err != nil {
		return nil, err
	}
	for _, e := range entries {
		if !e.IsDir() || strings.HasPrefix(e.Name(), ".") {
			continue
		}
		err := filepath.WalkDir(filepath.Join(root, e.Name()), func(p string, d fs.DirEntry, err error) error {
			if err != nil || d.IsDir() || !secretsfile.IsSecretsFile(d.Name()) {
				return err
			}
			rel, err := filepath.Rel(root, p)
			if err == nil {
				out = append(out, filepath.ToSlash(rel))
			}
			return err
		})
		if err != nil {
			return nil, err
		}
	}
	sort.Strings(out)
	return out, nil
}

func allEncrypted(secrets map[string]any) bool {
	for _, val := range secrets {
		s, _ := val.(string)
		if !strings.HasPrefix(s, "ENC[") {
			return false
		}
	}
	return true
}

// KeyName extrai o nome da chave de uma URL de chave do Key Vault (https://<kv>.vault.azure.net/keys/<nome>/<versão>).
func KeyName(keyURL string) string {
	parts := strings.Split(strings.TrimSuffix(keyURL, "/"), "/")
	for i, p := range parts {
		if p == "keys" && i+1 < len(parts) {
			return parts[i+1]
		}
	}
	return ""
}

func sopsKeyNames(meta map[string]any) []string {
	var out []string
	list, _ := meta["azure_kv"].([]any)
	for _, item := range list {
		if m, ok := item.(map[string]any); ok {
			if n, ok := m["name"].(string); ok {
				out = append(out, n)
			}
		}
	}
	return out
}

func contains(list []string, s string) bool {
	for _, x := range list {
		if x == s {
			return true
		}
	}
	return false
}

// catalogProblems confere os campos que apontam para catálogos do Falco ou para outros recursos do repo
// (mesmas regras do falco-run.sh validate).
func (v *Validator) catalogProblems(t catalog.ResourceType, solution, env string, params map[string]any) []string {
	var out []string
	for _, f := range t.Fields {
		raw, ok := params[f.Name]
		if !ok || raw == nil {
			continue
		}
		val := fmt.Sprint(raw)
		switch f.Kind {
		case catalog.KindSubnet:
			if v.Networks == nil {
				continue
			}
			sn, ok := v.Networks.Subnet(env, val)
			switch {
			case !ok:
				out = append(out, fmt.Sprintf("%s: subnet '%s' não existe no catálogo de %s (config/networks.json)", f.Name, val, env))
			case sn.Purpose != f.SubnetPurpose:
				out = append(out, fmt.Sprintf("%s: subnet '%s' é de %s, este campo precisa de uma subnet de %s", f.Name, val, sn.Purpose, f.SubnetPurpose))
			case params["location"] != nil && fmt.Sprint(params["location"]) != sn.Region:
				out = append(out, fmt.Sprintf("%s: subnet '%s' fica em %s, mas o recurso está em %v (use a mesma região)", f.Name, val, sn.Region, params["location"]))
			}
		case catalog.KindDomain:
			if v.Domains != nil && !v.Domains.Has(env, val) {
				out = append(out, fmt.Sprintf("%s: domínio '%s' não está em config/domains.json para %s (%s)", f.Name, val, env, strings.Join(v.Domains[env], ", ")))
			}
		case catalog.KindRef:
			refType := f.RefType(params)
			if refType == "resourcegroup" {
				continue
			}
			if _, ok := catalog.FindType(v.Types, refType); !ok {
				out = append(out, fmt.Sprintf("%s: tipo de recurso '%s' não existe", f.Name, refType))
				continue
			}
			ref := FilePath(Context{Solution: solution, Environment: env}, refType, val)
			raw, err := os.ReadFile(filepath.Join(v.Root, ref))
			if err != nil {
				out = append(out, fmt.Sprintf("%s: '%s' não existe (falta %s; crie o %s antes)", f.Name, val, ref, refType))
				continue
			}
			if f.RefSameRegion {
				var refDoc struct {
					Parameters struct {
						Location string `json:"location"`
					} `json:"parameters"`
				}
				loc := fmt.Sprint(params["location"])
				if json.Unmarshal(raw, &refDoc) == nil && refDoc.Parameters.Location != "" && refDoc.Parameters.Location != loc {
					out = append(out, fmt.Sprintf("%s: '%s' está em %s e este recurso em %s (precisam da mesma região)",
						f.Name, val, refDoc.Parameters.Location, loc))
				}
			}
		case catalog.KindRole:
			if v.Roles == nil {
				continue
			}
			role, ok := v.Roles.Find(val)
			if !ok {
				out = append(out, fmt.Sprintf("%s: role '%s' fora da lista permitida (config/roles.json)", f.Name, val))
				continue
			}
			if target, ok := params["target_type"]; ok {
				if !slices.Contains(role.Targets, fmt.Sprint(target)) {
					out = append(out, fmt.Sprintf("%s: '%s' não pode ser atribuída em %v (aceita: %s)", f.Name, val, target, strings.Join(role.Targets, ", ")))
				}
			}
		}
	}
	return out
}

// RequestProblems confere um pedido da CLI (antes de gravar) contra os catálogos e os recursos do repo.
func (v *Validator) RequestProblems(req Request) []string {
	params := map[string]any{}
	built := Build(req.Type, req.Ctx, req.Name, req.Values)
	for _, kv := range built {
		if kv.Key != "parameters" {
			continue
		}
		for _, p := range kv.Value.(OrderedMap) {
			params[p.Key] = p.Value
		}
	}
	return v.catalogProblems(req.Type, req.Ctx.Solution, req.Ctx.Environment, params)
}
