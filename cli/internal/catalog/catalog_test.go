package catalog

import (
	"testing"
	"testing/fstest"

	falco "github.com/RodrigoPretes/falco"
)

func TestLoadTypesFromRepo(t *testing.T) {
	types, err := LoadTypes(falco.Schemas)
	if err != nil {
		t.Fatal(err)
	}
	if len(types) < 2 || types[0].Name != "solution" {
		t.Fatalf("solution deve vir primeiro: %+v", types)
	}
	kv, ok := FindType(types, "keyvault")
	if !ok {
		t.Fatal("keyvault não encontrado")
	}
	want := []string{"solution", "environment", "name", "location", "sku_name", "public_network_access_enabled", "secrets", "secret_readers", "tags"}
	if len(kv.Fields) != len(want) {
		t.Fatalf("campos: %d, esperado %d", len(kv.Fields), len(want))
	}
	for i, f := range kv.Fields {
		if f.Name != want[i] {
			t.Errorf("campo %d = %s, esperado %s (ordem do schema)", i, f.Name, want[i])
		}
	}
	kinds := map[string]Kind{"sku_name": KindEnum, "public_network_access_enabled": KindBoolean, "secrets": KindSecrets,
		"secret_readers": KindStringList, "tags": KindStringMap, "location": KindRegion}
	for name, k := range kinds {
		f, _ := kv.Field(name)
		if f.Kind != k {
			t.Errorf("%s: kind %s, esperado %s", name, f.Kind, k)
		}
	}
	if f, _ := kv.Field("name"); !f.Required || f.Suggest == "" {
		t.Errorf("name deve ser obrigatório e ter sugestão: %+v", f)
	}
	if !kv.HasName() {
		t.Error("keyvault tem name")
	}
	if sol, _ := FindType(types, "solution"); sol.HasName() {
		t.Error("solution não tem name")
	}
}

func TestLoadSuperintendencias(t *testing.T) {
	fsys := fstest.MapFS{
		"config/superintendencias/credito.json":    {Data: []byte(`{"name":"credito","display_name":"Crédito","github_repository":"RodrigoPretes/credito","sops_key_url":"https://kv-falco-keys.vault.azure.net/keys/credito/abc"}`)},
		"config/superintendencias/financeiro.json": {Data: []byte(`{"github_repository":"RodrigoPretes/financeiro"}`)},
		"config/superintendencias/.gitkeep":        {Data: nil},
	}
	sups, err := LoadSuperintendencias(fsys)
	if err != nil {
		t.Fatal(err)
	}
	if len(sups) != 2 || sups[0].Name != "credito" || sups[1].Name != "financeiro" {
		t.Fatalf("%+v", sups)
	}
	if sups[0].Owner() != "RodrigoPretes" || sups[1].DisplayName != "financeiro" {
		t.Fatalf("%+v", sups)
	}
}
