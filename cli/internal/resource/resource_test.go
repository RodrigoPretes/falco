package resource

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	falco "github.com/RodrigoPretes/falco"
	"github.com/RodrigoPretes/falco/cli/internal/catalog"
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

func TestSuggestKeyVaultName(t *testing.T) {
	_, kv, _ := types(t)
	f, _ := kv.Field("name")
	cases := map[Context]string{
		{"credito", "pix", "hml"}:                            "kv-credito-pix-hml",
		{"credito", "emprestimos", "hml"}:                    "kv-credito-emprestim-hml",
		{"financeiro", "contas-a-pagar-fornecedores", "prd"}: "kv-financeiro-contas-prd",
	}
	for ctx, want := range cases {
		got := Suggest(f, ctx)
		if got != want {
			t.Errorf("%+v: %q, esperado %q", ctx, got, want)
		}
		if _, err := ParseValue(f, got); err != nil {
			t.Errorf("%+v: sugestão %q não passa no pattern: %v", ctx, got, err)
		}
	}
}

func TestBuildOrderAndEncode(t *testing.T) {
	_, kv, _ := types(t)
	ctx := Context{"credito", "emprestimos", "hml"}
	values := map[string]any{"sku_name": "standard", "secrets": map[string]string{"DB-PASSWORD": Placeholder}}
	raw, err := Encode(Build(kv, ctx, "kv-credito-emp-hml", values))
	if err != nil {
		t.Fatal(err)
	}
	s := string(raw)
	order := []string{`"falco"`, `"resource": "keyvault"`, `"schemaVersion": 1`, `"solution": "emprestimos"`, `"environment": "hml"`, `"name": "kv-credito-emp-hml"`, `"sku_name"`, `"secrets"`}
	last := -1
	for _, o := range order {
		i := strings.Index(s, o)
		if i <= last {
			t.Fatalf("ordem errada em %s:\n%s", o, s)
		}
		last = i
	}
	if ctx.ResourceGroup() != "rg-credito-emprestimos-hml" {
		t.Error(ctx.ResourceGroup())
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
	if m["DB-PASSWORD"] != Placeholder || m["API-KEY"] != "abc" {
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
	tags, _ := kv.Field("tags")
	if v, err := ParseValue(tags, "time=credito, custo=123"); err != nil || v.(map[string]string)["custo"] != "123" {
		t.Errorf("%v %v", v, err)
	}
}

func TestApplySet(t *testing.T) {
	_, kv, _ := types(t)
	values := Defaults(kv)
	if values["sku_name"] != "standard" || values["location"] != "brazilsouth" || values["public_network_access_enabled"] != true {
		t.Fatalf("defaults: %v", values)
	}
	for _, s := range []string{"secrets=A,B", "secrets.C=PREENCHA", "public_network_access_enabled=false", "tags.time=credito"} {
		if err := ApplySet(kv, values, s); err != nil {
			t.Fatal(s, err)
		}
	}
	if len(values["secrets"].(map[string]string)) != 3 || values["public_network_access_enabled"] != false {
		t.Fatalf("%v", values)
	}
	if err := ApplySet(kv, values, "solution=x"); err == nil {
		t.Error("solution não é configurável")
	}
	if err := ApplySet(kv, values, "nao-existe=1"); err == nil {
		t.Error("campo inexistente")
	}
	if m := MissingRequired(kv, "", values); len(m) != 1 || m[0] != "name" {
		t.Errorf("%v", m)
	}
}

func TestPlanWriteValidate(t *testing.T) {
	sol, kv, all := types(t)
	root := t.TempDir()
	ctx := Context{"credito", "emprestimos", "hml"}
	values := Defaults(kv)
	values["secrets"] = map[string]string{"DB-PASSWORD": Placeholder}
	req := Request{Ctx: ctx, Type: kv, SolutionType: sol, Name: "kv-credito-emp-hml", Values: values}

	files, err := Plan(root, req)
	if err != nil {
		t.Fatal(err)
	}
	if len(files) != 2 || files[0].Path != "emprestimos/hml/solution/emprestimos.json" ||
		files[1].Path != "emprestimos/hml/keyvault/kv-credito-emp-hml.json" {
		t.Fatalf("%+v", files)
	}
	if err := WriteFiles(root, files); err != nil {
		t.Fatal(err)
	}
	if _, err := Plan(root, req); err == nil {
		t.Error("não pode sobrescrever")
	}

	sup := &catalog.Superintendencia{Name: "credito", SopsKeyURL: "https://kv-falco-keys.vault.azure.net/keys/credito/v1"}
	v := &Validator{Root: root, Types: all, Superintendencia: sup}
	if p := v.ValidateFile(files[0].Path); len(p) != 0 {
		t.Errorf("solution deveria passar: %v", p)
	}
	p := v.ValidateFile(files[1].Path)
	if !hasMsg(p, "sem valor") || !hasMsg(p, "falco encrypt --credito") {
		t.Errorf("esperava placeholder + sem criptografia: %v", p)
	}

	// Simula arquivo criptografado com a chave de outra superintendência.
	enc := `{"falco":{"resource":"keyvault","schemaVersion":1},"parameters":{"solution":"emprestimos","environment":"hml","name":"kv-credito-emp-hml","secrets":{"DB-PASSWORD":"ENC[AES256_GCM,data:x]"}},"sops":{"azure_kv":[{"vault_url":"https://kv-falco-keys.vault.azure.net","name":"financeiro","version":"v1"}]}}`
	write(t, root, files[1].Path, enc)
	if p := v.ValidateFile(files[1].Path); !hasMsg(p, "chave financeiro") {
		t.Errorf("esperava chave errada: %v", p)
	}
	write(t, root, files[1].Path, strings.Replace(enc, `"name":"financeiro"`, `"name":"credito"`, 1))
	if p := v.ValidateFile(files[1].Path); len(p) != 0 {
		t.Errorf("criptografado com a chave certa deveria passar: %v", p)
	}

	// Caminho fora da convenção, tipo inexistente, nome divergente, solution ausente.
	write(t, root, "docs/x.md", "x")
	write(t, root, "emprestimos/hml/vm/vm1.json", "{}")
	write(t, root, "outra/prd/keyvault/kv-a.json", strings.NewReplacer(`"emprestimos"`, `"outra"`, `"hml"`, `"prd"`, `ENC[AES256_GCM,data:x]`, "x").Replace(enc))
	checks := map[string]string{
		"docs/x.md":                    "fora da convenção",
		"emprestimos/hml/vm/vm1.json":  "não existe no Falco",
		"outra/prd/keyvault/kv-a.json": "parameters.name",
	}
	for f, msg := range checks {
		if p := v.ValidateFile(f); !hasMsg(p, msg) {
			t.Errorf("%s: esperava %q em %v", f, msg, p)
		}
	}
	if p := v.ValidateFile("outra/prd/keyvault/kv-a.json"); !hasMsg(p, "falta outra/prd/solution/outra.json") {
		t.Errorf("esperava solution ausente: %v", p)
	}

	list, _ := ResourceFiles(root)
	if len(list) != 5 {
		t.Errorf("ResourceFiles: %v", list)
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
