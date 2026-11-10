package catalog

import (
	"testing"

	falco "github.com/RodrigoPretes/falco"
)

func TestRegionsAndSchemasAgree(t *testing.T) {
	r, err := LoadRegions(falco.Regions)
	if err != nil {
		t.Fatal(err)
	}
	if r.Default("hml") != "eastus2" || r.Default("prd") != "brazilsouth" || r.ResourceGroup != "brazilsouth" {
		t.Fatalf("padrões: %+v", r)
	}
	types, err := LoadTypes(falco.Schemas)
	if err != nil {
		t.Fatal(err)
	}
	want := r.Names()
	for _, ty := range types {
		for _, f := range ty.Fields {
			if f.Kind != KindRegion {
				continue
			}
			if len(f.Enum) != len(want) {
				t.Fatalf("%s.%s: enum %v != config/regions.json %v", ty.Name, f.Name, f.Enum, want)
			}
			for i := range want {
				if f.Enum[i] != want[i] {
					t.Errorf("%s.%s: enum %v != config/regions.json %v", ty.Name, f.Name, f.Enum, want)
				}
			}
		}
	}
	sol, _ := FindType(types, "solution")
	if loc, _ := sol.Field("location"); loc.Default != r.ResourceGroup {
		t.Errorf("solution.location deve ser %s (RG sempre no Brasil): %v", r.ResourceGroup, loc.Default)
	}
}

func TestLoadRegionsRejectsUnknownDefault(t *testing.T) {
	_, err := LoadRegions([]byte(`{"resource_group":"brazilsouth","defaults":{"hml":"marte"},"regions":[{"name":"brazilsouth"}]}`))
	if err == nil {
		t.Error("padrão fora da lista deveria falhar")
	}
}

func TestAskedFields(t *testing.T) {
	types, _ := LoadTypes(falco.Schemas)
	kv, _ := FindType(types, "keyvault")
	for _, f := range kv.Fields {
		if f.Asked() {
			t.Errorf("keyvault: %s não deveria ser perguntado (só o nome, que é pedido à parte)", f.Name)
		}
	}
	if _, ok := kv.SecretsField(); !ok {
		t.Error("keyvault tem campo de segredos")
	}
}
