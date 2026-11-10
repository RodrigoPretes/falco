package secretsfile

import (
	"strings"
	"testing"
)

const pattern = "^[a-zA-Z0-9-]{1,127}$"

func TestRenderAndParse(t *testing.T) {
	info := Info{ResourceName: "kv-x", ResourcePath: "pix/hml/keyvault/kv-x.json", Superintendencia: "credito", DisplayName: "Crédito", Environment: "hml"}
	tpl, err := Render(info, nil)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(tpl), ExampleName) || !strings.Contains(string(tpl), "falco encrypt --credito pix/hml/keyvault/kv-x.json") {
		t.Fatalf("template:\n%s", tpl)
	}
	if _, err := Parse(tpl, pattern); err == nil || !strings.Contains(err.Error(), "troque o exemplo") {
		t.Errorf("template intocado deveria falhar: %v", err)
	}
	filled := strings.Replace(string(tpl), `"`+ExampleName+`": "`+ExampleValue+`"`, `"DB-PASSWORD": "s3nh@", "API-KEY": "abc"`, 1)
	vars, err := Parse([]byte(filled), pattern)
	if err != nil {
		t.Fatal(err, filled)
	}
	if len(vars) != 2 || vars["DB-PASSWORD"] != "s3nh@" {
		t.Errorf("%v", vars)
	}
	// Round-trip: Render com valores existentes e Parse de volta.
	again, _ := Render(info, vars)
	if back, err := Parse(again, pattern); err != nil || back["API-KEY"] != "abc" {
		t.Errorf("%v %v", back, err)
	}
}

func TestParseErrors(t *testing.T) {
	cases := map[string]string{
		`{"_leia-me": ["x"]}`:           "nenhuma variável",
		`{"DB_PASSWORD": "x"}`:          "nome inválido",
		`{"DB-PASSWORD": ""}`:           "preencha",
		`{"DB-PASSWORD": "valor real"}`: "preencha",
		`{"DB-PASSWORD": 123}`:          "texto",
		`{"DB-PASSWORD": "x",}`:         "JSON inválido",
	}
	for in, want := range cases {
		_, err := Parse([]byte(in), pattern)
		if err == nil || !strings.Contains(err.Error(), want) {
			t.Errorf("%s: esperava %q, veio %v", in, want, err)
		}
	}
}

func TestPaths(t *testing.T) {
	if PathFor("a/hml/keyvault/kv.json") != "a/hml/keyvault/kv.secrets.json" || ResourceFor("a/kv.secrets.json") != "a/kv.json" {
		t.Error("paths")
	}
	if !IsSecretsFile("kv.secrets.json") || IsSecretsFile("kv.json") {
		t.Error("IsSecretsFile")
	}
}
