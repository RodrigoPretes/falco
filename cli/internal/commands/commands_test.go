package commands

import (
	"bytes"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// repoTemp cria um repositório git com remote de uma superintendência e entra nele.
func repoTemp(t *testing.T, name string) string {
	t.Helper()
	dir := filepath.Join(t.TempDir(), name)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	for _, args := range [][]string{{"init", "-q"}, {"remote", "add", "origin", "https://github.com/RodrigoPretes/" + name + ".git"}} {
		if out, err := exec.Command("git", append([]string{"-C", dir}, args...)...).CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v %s", args, err, out)
		}
	}
	t.Chdir(dir)
	return dir
}

func run(t *testing.T, args ...string) (string, error) {
	t.Helper()
	root, err := NewRoot()
	if err != nil {
		t.Fatal(err)
	}
	var out bytes.Buffer
	root.SetOut(&out)
	root.SetErr(&out)
	root.SetArgs(args)
	err = root.Execute()
	return out.String(), err
}

func TestNewAndValidate(t *testing.T) {
	dir := repoTemp(t, "credito")
	out, err := run(t, "new", "keyvault", "--solution", "emprestimos", "--env", "hml", "--set", "secrets=DB-PASSWORD")
	if err != nil {
		t.Fatal(err, out)
	}
	for _, f := range []string{"emprestimos/hml/solution/emprestimos.json", "emprestimos/hml/keyvault/kv-credito-emprestim-hml.json"} {
		if _, err := os.Stat(filepath.Join(dir, f)); err != nil {
			t.Errorf("%s não criado: %s", f, out)
		}
	}
	if !strings.Contains(out, "falco encrypt --credito") {
		t.Errorf("próximos passos sem encrypt: %s", out)
	}
	// Segredo com placeholder e sem criptografia: validate reprova.
	if out, err := run(t, "validate"); err == nil || !strings.Contains(out, "PREENCHA") && !strings.Contains(out, "sem valor") {
		t.Errorf("validate deveria reprovar: %v %s", err, out)
	}
	// Solution sozinha em prd passa.
	if out, err := run(t, "new", "solution", "--solution", "emprestimos", "--env", "prd"); err != nil {
		t.Fatal(err, out)
	}
	if out, err := run(t, "validate", "emprestimos/prd/solution/emprestimos.json"); err != nil {
		t.Errorf("solution válida reprovada: %v %s", err, out)
	}
	// Não sobrescreve.
	if _, err := run(t, "new", "solution", "--solution", "emprestimos", "--env", "prd"); err == nil {
		t.Error("deveria recusar sobrescrever")
	}
}

func TestNewRejectsInvalidInput(t *testing.T) {
	repoTemp(t, "credito")
	cases := [][]string{
		{"new", "keyvault", "--solution", "Emprestimos", "--env", "hml"},
		{"new", "keyvault", "--solution", "emprestimos", "--env", "dev"},
		{"new", "keyvault", "--solution", "emprestimos", "--env", "hml", "--set", "secrets=DB_PASSWORD"},
		{"new", "vm", "--solution", "emprestimos", "--env", "hml"},
	}
	for _, c := range cases {
		if out, err := run(t, c...); err == nil {
			t.Errorf("%v deveria falhar: %s", c, out)
		}
	}
}

func TestEncryptRequiresSup(t *testing.T) {
	repoTemp(t, "credito")
	if _, err := run(t, "encrypt", "x.json"); err == nil || !strings.Contains(err.Error(), "informe a superintendência") {
		t.Errorf("esperava pedir a superintendência: %v", err)
	}
}
