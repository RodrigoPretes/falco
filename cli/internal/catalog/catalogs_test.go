package catalog

import (
	"slices"
	"testing"

	falco "github.com/RodrigoPretes/falco"
)

func TestCatalogsFromRepo(t *testing.T) {
	regions, err := LoadRegions(falco.Regions)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := LoadNetworks(falco.Networks, regions); err != nil {
		t.Fatal(err)
	}
	domains, err := LoadDomains(falco.Domains)
	if err != nil {
		t.Fatal(err)
	}
	for _, env := range []string{"hml", "prd"} {
		if len(domains[env]) == 0 {
			t.Errorf("config/domains.json sem domínio para %s", env)
		}
	}
	if _, err := LoadRoles(falco.Roles); err != nil {
		t.Fatal(err)
	}
}

// Schemas e catálogos precisam concordar: enum de role == config/roles.json, targets das roles dentro do enum
// target_type do roleassignment, refs apontando para tipos existentes, ordem declarada.
func TestSchemasAndCatalogsAgree(t *testing.T) {
	types, err := LoadTypes(falco.Schemas)
	if err != nil {
		t.Fatal(err)
	}
	roles, err := LoadRoles(falco.Roles)
	if err != nil {
		t.Fatal(err)
	}
	names := map[string]bool{"resourcegroup": true}
	for _, ty := range types {
		names[ty.Name] = true
		if ty.Order == DefaultOrder {
			t.Errorf("%s: declare x-falco-order no schema (ordem de processamento na pipeline)", ty.Name)
		}
	}
	for _, ty := range types {
		for _, f := range ty.Fields {
			switch f.Kind {
			case KindRole:
				if !slices.Equal(f.Enum, roles.Names()) {
					t.Errorf("%s.%s: enum %v != config/roles.json %v", ty.Name, f.Name, f.Enum, roles.Names())
				}
			case KindRef:
				if f.Ref != "" && !names[f.Ref] {
					t.Errorf("%s.%s: x-falco-ref %s não existe", ty.Name, f.Name, f.Ref)
				}
				if f.RefFrom != "" {
					if _, ok := ty.Field(f.RefFrom); !ok {
						t.Errorf("%s.%s: x-falco-ref-from %s não existe", ty.Name, f.Name, f.RefFrom)
					}
				}
			}
			for dep := range f.When {
				if _, ok := ty.Field(dep); !ok {
					t.Errorf("%s.%s: x-falco-when cita campo inexistente %s", ty.Name, f.Name, dep)
				}
			}
		}
	}
	ra, ok := FindType(types, "roleassignment")
	if !ok {
		t.Fatal("roleassignment não encontrado")
	}
	target, _ := ra.Field("target_type")
	for _, v := range target.Enum {
		if !names[v] {
			t.Errorf("roleassignment.target_type: %s não é um tipo do Falco", v)
		}
	}
	for _, r := range roles {
		for _, tg := range r.Targets {
			if !slices.Contains(target.Enum, tg) {
				t.Errorf("config/roles.json: %s tem target %s fora de roleassignment.target_type %v", r.Name, tg, target.Enum)
			}
		}
	}
	if loc, _ := ra.Field("location"); loc.Default != "brazilsouth" || loc.Kind == KindRegion {
		t.Errorf("roleassignment.location deve ser fixo em brazilsouth: %+v", loc)
	}
	sol, _ := FindType(types, "solution")
	if sol.Order != 0 || ra.Order <= sol.Order {
		t.Errorf("ordem: solution %d, roleassignment %d", sol.Order, ra.Order)
	}
}

func TestLoadRolesRejectsPrivileged(t *testing.T) {
	for _, name := range ForbiddenRoles {
		raw := []byte(`{"roles":[{"name":"` + name + `","id":"x","targets":["resourcegroup"]}]}`)
		if _, err := LoadRoles(raw); err == nil {
			t.Errorf("%s deveria ser recusada", name)
		}
	}
}

func TestNetworksFilter(t *testing.T) {
	regions, _ := LoadRegions(falco.Regions)
	raw := []byte(`{"environments":{"hml":{"subnets":{
		"app-b":{"id":"/x/b","region":"eastus2","purpose":"appservice"},
		"app-a":{"id":"/x/a","region":"eastus2","purpose":"appservice"},
		"app-br":{"id":"/x/br","region":"brazilsouth","purpose":"appservice"},
		"pe":{"id":"/x/pe","region":"eastus2","purpose":"privateendpoint"}}}}}`)
	n, err := LoadNetworks(raw, regions)
	if err != nil {
		t.Fatal(err)
	}
	got := n.SubnetsFor("hml", "appservice", "eastus2")
	if len(got) != 2 || got[0].Key != "app-a" || got[1].Key != "app-b" {
		t.Errorf("filtro por propósito/região: %+v", got)
	}
	if len(n.SubnetsFor("prd", "appservice", "")) != 0 {
		t.Error("prd não tem subnets")
	}
	if _, err := LoadNetworks([]byte(`{"environments":{"hml":{"subnets":{"x":{"id":"/x","region":"marte","purpose":"vm"}}}}}`), regions); err == nil {
		t.Error("região fora da lista deveria falhar")
	}
	if _, err := LoadNetworks([]byte(`{"environments":{"hml":{"subnets":{"x":{"id":"/x","region":"eastus2","purpose":"banco"}}}}}`), regions); err == nil {
		t.Error("purpose inválido deveria falhar")
	}
}

func TestParseTypeNewKinds(t *testing.T) {
	raw := []byte(`{"x-falco-order": 20, "properties": {"parameters": {"required": ["plan"], "properties": {
		"plan": {"type": "string", "x-falco-kind": "ref", "x-falco-ref": "appserviceplan"},
		"subnet": {"type": "string", "x-falco-kind": "subnet", "x-falco-subnet-purpose": "appservice"},
		"domain": {"type": "string", "x-falco-kind": "domain"},
		"mode": {"enum": ["a", "b"]},
		"only_b": {"type": "string", "x-falco-when": {"mode": "b"}},
		"rules": {"type": "array", "items": {"type": "object"}, "x-falco-ask": true}}}}}`)
	ty, err := ParseType("teste", raw)
	if err != nil {
		t.Fatal(err)
	}
	if ty.Order != 20 {
		t.Errorf("order %d", ty.Order)
	}
	kinds := map[string]Kind{"plan": KindRef, "subnet": KindSubnet, "domain": KindDomain, "rules": KindObjectList}
	for n, k := range kinds {
		if f, _ := ty.Field(n); f.Kind != k {
			t.Errorf("%s: %s, esperado %s", n, f.Kind, k)
		}
	}
	if f, _ := ty.Field("rules"); f.Asked() {
		t.Error("object-list nunca é perguntado")
	}
	onlyB, _ := ty.Field("only_b")
	if onlyB.Applies(map[string]any{"mode": "a"}) || !onlyB.Applies(map[string]any{"mode": "b"}) {
		t.Error("x-falco-when")
	}
	if _, err := ParseType("x", []byte(`{"properties":{"parameters":{"properties":{"s":{"x-falco-kind":"subnet","x-falco-subnet-purpose":"banco"}}}}}`)); err == nil {
		t.Error("purpose inválido deveria falhar")
	}
	if _, err := ParseType("x", []byte(`{"properties":{"parameters":{"properties":{"r":{"x-falco-kind":"ref"}}}}}`)); err == nil {
		t.Error("ref sem tipo deveria falhar")
	}
}
