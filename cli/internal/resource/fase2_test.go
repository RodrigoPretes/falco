package resource

import (
	"testing"

	falco "github.com/RodrigoPretes/falco"
	"github.com/RodrigoPretes/falco/cli/internal/catalog"
)

func TestSuggestAlphanumericNames(t *testing.T) {
	_, _, all := types(t)
	cases := []struct {
		typ  string
		c    Context
		want string
	}{
		{"storage", ctx("credito", "pix", "hml", "eastus2"), "stcreditopixhml"},
		{"storage", ctx("financeiro", "contas-a-pagar", "prd", "brazilsouth"), "stfinanceirocontasapaprd"},
		{"containerregistry", ctx("credito", "cartao-credito", "hml", "eastus2"), "acrcreditocartaocreditohml"},
		{"servicebus", ctx("credito", "pix", "hml", "eastus2"), "sb-credito-pix-hml"},
	}
	for _, tc := range cases {
		ty, ok := catalog.FindType(all, tc.typ)
		if !ok {
			t.Fatalf("tipo %s", tc.typ)
		}
		f, _ := ty.Field("name")
		got := Suggest(f, tc.c)
		if got != tc.want {
			t.Errorf("%s %+v: %q, esperado %q", tc.typ, tc.c, got, tc.want)
		}
		if _, err := ParseValue(f, got); err != nil {
			t.Errorf("%s: sugestão %q não passa no pattern: %v", tc.typ, got, err)
		}
	}
}

func TestNumericEnum(t *testing.T) {
	_, _, all := types(t)
	sb, _ := catalog.FindType(all, "servicebus")
	f, _ := sb.Field("capacity")
	v, err := ParseValue(f, "4")
	if err != nil || v != 4 {
		t.Errorf("capacity deve virar número: %#v %v", v, err)
	}
	if _, err := ParseValue(f, "3"); err == nil {
		t.Error("3 não é capacidade válida")
	}
	if sku, _ := sb.Field("sku"); sku.EnumNumeric {
		t.Error("sku é enum de texto")
	}
}

func TestSubnetCatalog(t *testing.T) {
	_, _, all := types(t)
	regions, _ := catalog.LoadRegions(falco.Regions)
	nets, err := catalog.LoadNetworks([]byte(`{"environments":{"hml":{"subnets":{
		"pe-eus2":{"id":"/x/pe","region":"eastus2","purpose":"privateendpoint"},
		"app-eus2":{"id":"/x/app","region":"eastus2","purpose":"appservice"}}}}}`), regions)
	if err != nil {
		t.Fatal(err)
	}
	root := t.TempDir()
	write(t, root, "pix/hml/solution/pix.json",
		`{"falco":{"resource":"solution","schemaVersion":1},"parameters":{"solution":"pix","environment":"hml","location":"brazilsouth"}}`)
	v := &Validator{Root: root, Types: all, Networks: &nets}
	f := "pix/hml/storage/stcreditopixhml.json"
	doc := func(loc, subnet string) string {
		return `{"falco":{"resource":"storage","schemaVersion":1},"parameters":{"solution":"pix","environment":"hml",` +
			`"name":"stcreditopixhml","location":"` + loc + `","private_endpoint_subnet":"` + subnet + `"}}`
	}
	write(t, root, f, doc("eastus2", "pe-eus2"))
	if p := v.ValidateFile(f); len(p) != 0 {
		t.Errorf("deveria passar: %v", p)
	}
	for msg, content := range map[string]string{
		"não existe no catálogo": doc("eastus2", "nao-existe"),
		"é de appservice":        doc("eastus2", "app-eus2"),
		"use a mesma região":     doc("brazilsouth", "pe-eus2"),
	} {
		write(t, root, f, content)
		if p := v.ValidateFile(f); !hasMsg(p, msg) {
			t.Errorf("esperava %q: %v", msg, p)
		}
	}
	// Service Bus Standard com subnet: o schema recusa (private endpoint só no Premium).
	sbf := "pix/hml/servicebus/sb-credito-pix-hml.json"
	write(t, root, sbf, `{"falco":{"resource":"servicebus","schemaVersion":1},"parameters":{"solution":"pix","environment":"hml",`+
		`"name":"sb-credito-pix-hml","location":"eastus2","sku":"Standard","private_endpoint_subnet":"pe-eus2"}}`)
	if p := v.ValidateFile(sbf); !hasMsg(p, "schema") {
		t.Errorf("Standard com subnet deveria falhar no schema: %v", p)
	}
}
