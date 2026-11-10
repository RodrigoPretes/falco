package resource

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	falco "github.com/RodrigoPretes/falco"
	"github.com/RodrigoPretes/falco/cli/internal/catalog"
	"github.com/RodrigoPretes/falco/cli/internal/secretsfile"
)

func types(t *testing.T) (catalog.ResourceType, catalog.ResourceType, []catalog.ResourceType) {
	t.Helper()
	all, err := catalog.LoadTypes(falco.Schemas)
	if err != nil {
		t.Fatal(err)
	}
	sol, _ := catalog.FindType(all, "solution")
	kv, _ := catalog.FindType(all, "keyvault")
	return sol, kv, all
}

func ctx(sup, sol, env, region string) Context {
	return Context{Superintendencia: sup, Solution: sol, Environment: env, Region: region}
}

func TestSuggestKeyVaultName(t *testing.T) {
	_, kv, _ := types(t)
	f, _ := kv.Field("name")
	cases := map[Context]string{
		ctx("credito", "pix", "hml", "eastus2"):                                "kv-credito-pix-hml",
		ctx("credito", "emprestimos", "hml", "eastus2"):                        "kv-credito-emprestim-hml",
		ctx("financeiro", "contas-a-pagar-fornecedores", "prd", "brazilsouth"): "kv-financeiro-contas-prd",
	}
	for c, want := range cases {
		got := Suggest(f, c)
		if got != want {
			t.Errorf("%+v: %q, esperado %q", c, got, want)
		}
		if _, err := ParseValue(f, got); err != nil {
			t.Errorf("%+v: sugestão %q não passa no pattern: %v", c, got, err)
		}
	}
}

func TestBuildWithRegion(t *testing.T) {
	_, kv, _ := types(t)
	c := ctx("credito", "emprestimos", "hml", "eastus2")
	raw, err := Encode(Build(kv, c, "kv-credito-emp-hml", Defaults(kv)))
	if err != nil {
		t.Fatal(err)
	}
	s := string(raw)
	order := []string{`"falco"`, `"resource": "keyvault"`, `"schemaVersion": 1`, `"solution": "emprestimos"`,
		`"environment": "hml"`, `"name": "kv-credito-emp-hml"`, `"location": "eastus2"`, `"sku_name": "standard"`,
		`"public_network_access_enabled": true`}
	last := -1
	for _, o := range order {
		i := strings.Index(s, o)
		if i <= last {
			t.Fatalf("ordem errada em %s:\n%s", o, s)
		}
		last = i
	}
	if strings.Contains(s, "secrets") || strings.Contains(s, "tags") || strings.Contains(s, "secret_readers") {
		t.Errorf("opcionais sem default não devem ir para o JSON:\n%s", s)
	}
	if c.ResourceGroup() != "rg-credito-emprestimos-hml" {
		t.Error(c.ResourceGroup())
	}
}

func TestParseValue(t *testing.T) {
	_, kv, _ := types(t)
	sec, _ := kv.Field("secrets")
	v, err := ParseValue(sec, "DB-PASSWORD, API-KEY=abc")
	if err != nil {
		t.Fatal(err)
	}
	m := v.(map[string]string)
	if m["DB-PASSWORD"] != secretsfile.ExampleValue || m["API-KEY"] != "abc" {
		t.Fatalf("%v", m)
	}
	if _, err := ParseValue(sec, "DB_PASSWORD"); err == nil {
		t.Error("underscore deveria falhar")
	}
	readers, _ := kv.Field("secret_readers")
	if _, err := ParseValue(readers, "nao-e-guid"); err == nil {
		t.Error("guid inválido deveria falhar")
	}
	if v, _ := ParseValue(readers, ""); v != nil {
		t.Error("vazio em opcional deve ser nil")
	}
	pub, _ := kv.Field("public_network_access_enabled")
	if v, _ := ParseValue(pub, "não"); v != false {
		t.Error("não -> false")
	}
}

func TestApplySet(t *testing.T) {
	_, kv, _ := types(t)
	values := Defaults(kv)
	if values["sku_name"] != "standard" || values["public_network_access_enabled"] != true {
		t.Fatalf("defaults: %v", values)
	}
	if _, ok := values["location"]; ok {
		t.Fatal("location é de contexto (região), não default")
	}
	for _, s := range []string{"secrets=A,B", "secrets.C=valor", "public_network_access_enabled=false", "tags.time=credito"} {
		if err := ApplySet(kv, values, s); err != nil {
			t.Fatal(s, err)
		}
	}
	if len(values["secrets"].(map[string]string)) != 3 || values["public_network_access_enabled"] != false {
		t.Fatalf("%v", values)
	}
	for _, bad := range []string{"solution=x", "location=eastus", "nao-existe=1"} {
		if err := ApplySet(kv, values, bad); err == nil {
			t.Errorf("%s deveria falhar", bad)
		}
	}
	if m := MissingRequired(kv, "", values); len(m) != 1 || m[0] != "name" {
		t.Errorf("%v", m)
	}
}

func TestPlanCreatesSolutionInBrazilAndSecretsFile(t *testing.T) {
	sol, kv, all := types(t)
	root := t.TempDir()
	c := ctx("credito", "emprestimos", "hml", "eastus2")
	values := Defaults(kv)
	values["secrets"] = map[string]string{"DB-PASSWORD": secretsfile.ExampleValue}
	req := Request{Ctx: c, SupDisplay: "Crédito", Type: kv, SolutionType: sol, Name: "kv-credito-emp-hml", Values: values}

	files, err := Plan(root, req)
	if err != nil {
		t.Fatal(err)
	}
	want := []string{
		"emprestimos/hml/solution/emprestimos.json",
		"emprestimos/hml/keyvault/kv-credito-emp-hml.json",
		"emprestimos/hml/keyvault/kv-credito-emp-hml.secrets.json",
	}
	if len(files) != len(want) {
		t.Fatalf("%+v", files)
	}
	for i, f := range files {
		if f.Path != want[i] {
			t.Errorf("arquivo %d = %s, esperado %s", i, f.Path, want[i])
		}
	}
	if !strings.Contains(string(files[0].Content), `"location": "brazilsouth"`) {
		t.Errorf("solution deve ficar em brazilsouth:\n%s", files[0].Content)
	}
	if !strings.Contains(string(files[1].Content), `"location": "eastus2"`) || strings.Contains(string(files[1].Content), "secrets") {
		t.Errorf("KV com a região escolhida e sem segredos:\n%s", files[1].Content)
	}
	sec := string(files[2].Content)
	if files[2].Kind != KindSecrets || !strings.Contains(sec, "_leia-me") || !strings.Contains(sec, `"DB-PASSWORD": "valor real"`) ||
		!strings.Contains(sec, "falco encrypt --credito emprestimos/hml/keyvault/kv-credito-emp-hml.json") {
		t.Errorf("arquivo de segredos inesperado:\n%s", sec)
	}
	if err := WriteFiles(root, files); err != nil {
		t.Fatal(err)
	}
	if _, err := Plan(root, req); err == nil {
		t.Error("não pode sobrescrever")
	}

	// Validação: KV sem segredos passa; o .secrets.json não é recurso, mas aparece como pendente.
	sup := &catalog.Superintendencia{Name: "credito", SopsKeyURL: "https://kv-falco-keys.vault.azure.net/keys/credito/v1"}
	v := &Validator{Root: root, Types: all, Superintendencia: sup}
	list, _ := ResourceFiles(root)
	if len(list) != 2 {
		t.Fatalf("ResourceFiles deve ignorar .secrets.json: %v", list)
	}
	for _, f := range list {
		if p := v.ValidateFile(f); len(p) != 0 {
			t.Errorf("%s: %v", f, p)
		}
	}
	if pend, _ := SecretsFiles(root); len(pend) != 1 || pend[0] != want[2] {
		t.Errorf("SecretsFiles: %v", pend)
	}

	// Região fora da lista é barrada pelo schema.
	write(t, root, want[1], strings.Replace(string(files[1].Content), "eastus2", "japaneast", 1))
	if p := v.ValidateFile(want[1]); !hasMsg(p, "schema") {
		t.Errorf("região fora da lista deveria falhar: %v", p)
	}
}

func TestValidateEncryption(t *testing.T) {
	_, _, all := types(t)
	root := t.TempDir()
	write(t, root, "emprestimos/hml/solution/emprestimos.json",
		`{"falco":{"resource":"solution","schemaVersion":1},"parameters":{"solution":"emprestimos","environment":"hml","location":"brazilsouth"}}`)
	sup := &catalog.Superintendencia{Name: "credito", SopsKeyURL: "https://kv-falco-keys.vault.azure.net/keys/credito/v1"}
	v := &Validator{Root: root, Types: all, Superintendencia: sup}
	f := "emprestimos/hml/keyvault/kv-a.json"

	plain := `{"falco":{"resource":"keyvault","schemaVersion":1},"parameters":{"solution":"emprestimos","environment":"hml","name":"kv-a","location":"eastus2","secrets":{"DB-PASSWORD":"x"}}}`
	write(t, root, f, plain)
	if p := v.ValidateFile(f); !hasMsg(p, "falco encrypt --credito") {
		t.Errorf("texto puro deveria falhar: %v", p)
	}
	enc := `{"falco":{"resource":"keyvault","schemaVersion":1},"parameters":{"solution":"emprestimos","environment":"hml","name":"kv-a","location":"eastus2","secrets":{"DB-PASSWORD":"ENC[AES256_GCM,data:x]"}},"sops":{"azure_kv":[{"name":"financeiro"}]}}`
	write(t, root, f, enc)
	if p := v.ValidateFile(f); !hasMsg(p, "chave financeiro") {
		t.Errorf("chave errada: %v", p)
	}
	write(t, root, f, strings.Replace(enc, `"financeiro"`, `"credito"`, 1))
	if p := v.ValidateFile(f); len(p) != 0 {
		t.Errorf("deveria passar: %v", p)
	}
	write(t, root, "docs/x.md", "x")
	if p := v.ValidateFile("docs/x.md"); !hasMsg(p, "fora da convenção") {
		t.Errorf("%v", p)
	}
}

func TestOrderedSetInOrder(t *testing.T) {
	raw := []byte(`{"falco":{"a":1},"parameters":{"solution":"s","name":"n","tags":{"x":"y"}},"sops":{"k":1}}`)
	doc, err := DecodeOrdered(raw)
	if err != nil {
		t.Fatal(err)
	}
	p, _ := doc.Get("parameters")
	params, _ := DecodeOrdered(p.(json.RawMessage))
	params = params.SetInOrder("secrets", map[string]string{"A": "1"}, []string{"solution", "name", "secrets", "tags"})
	doc = doc.SetInOrder("parameters", params, nil).Delete("sops")
	out, _ := Encode(doc)
	s := string(out)
	if strings.Contains(s, "sops") || strings.Index(s, `"secrets"`) > strings.Index(s, `"tags"`) || strings.Index(s, `"secrets"`) < strings.Index(s, `"name"`) {
		t.Errorf("ordem/remoção errada:\n%s", s)
	}
}

func hasMsg(ps []Problem, sub string) bool {
	for _, p := range ps {
		if strings.Contains(p.Msg, sub) {
			return true
		}
	}
	return false
}

func write(t *testing.T, root, rel, content string) {
	t.Helper()
	full := filepath.Join(root, rel)
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(full, []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}
}

func TestKeyName(t *testing.T) {
	if KeyName("https://kv-falco-keys.vault.azure.net/keys/credito/3f89") != "credito" {
		t.Error("KeyName")
	}
}
