package commands

import (
	"bytes"
	"encoding/json"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/RodrigoPretes/falco/cli/internal/resource"
	"github.com/RodrigoPretes/falco/cli/internal/sops"
)

// fakeSops simula o sops: "criptografa" trocando cada segredo por ENC[<valor>] e grava o bloco sops com o nome
// da chave; "descriptografa" fazendo o inverso. fail força erro no encrypt.
type fakeSops struct{ fail bool }

func (f *fakeSops) Encrypt(dir, keyURL, file string) error {
	if f.fail {
		return errors.New("sops falhou (simulado)")
	}
	return rewrite(filepath.Join(dir, file), func(doc map[string]any) {
		params := doc["parameters"].(map[string]any)
		if sec, ok := params["secrets"].(map[string]any); ok {
			for k, v := range sec {
				sec[k] = "ENC[" + v.(string) + "]"
			}
		}
		doc["sops"] = map[string]any{"azure_kv": []any{map[string]any{"name": resource.KeyName(keyURL)}}}
	})
}

func (f *fakeSops) Decrypt(dir, file string) ([]byte, error) {
	raw, err := os.ReadFile(filepath.Join(dir, file))
	if err != nil {
		return nil, err
	}
	var doc map[string]any
	_ = json.Unmarshal(raw, &doc)
	if sec, ok := doc["parameters"].(map[string]any)["secrets"].(map[string]any); ok {
		for k, v := range sec {
			sec[k] = strings.TrimSuffix(strings.TrimPrefix(v.(string), "ENC["), "]")
		}
	}
	delete(doc, "sops")
	return json.Marshal(doc)
}

func (f *fakeSops) Edit(dir, file string) error { return nil }

func rewrite(path string, fn func(map[string]any)) error {
	raw, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	var doc map[string]any
	if err := json.Unmarshal(raw, &doc); err != nil {
		return err
	}
	fn(doc)
	out, _ := json.MarshalIndent(doc, "", "  ")
	return os.WriteFile(path, out, 0o600)
}

var fake = &fakeSops{}

func init() { newSopsRunner = func() sops.Runner { return fake } }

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

func read(t *testing.T, dir, rel string) string {
	t.Helper()
	raw, err := os.ReadFile(filepath.Join(dir, rel))
	if err != nil {
		t.Fatal(err)
	}
	return string(raw)
}

const (
	kvRel  = "pix/hml/keyvault/kv-credito-pix-hml.json"
	secRel = "pix/hml/keyvault/kv-credito-pix-hml.secrets.json"
)

func TestFluxoKeyVault(t *testing.T) {
	fake.fail = false
	dir := repoTemp(t, "credito")
	out, err := run(t, "new", "keyvault", "--solution", "pix", "--env", "hml")
	if err != nil {
		t.Fatal(err, out)
	}
	if !strings.Contains(read(t, dir, "pix/hml/solution/pix.json"), `"location": "brazilsouth"`) {
		t.Error("RG deve ficar em brazilsouth")
	}
	if !strings.Contains(read(t, dir, kvRel), `"location": "eastus2"`) {
		t.Error("hml deve usar eastus2 por padrão")
	}
	if !strings.Contains(out, "falco encrypt --credito "+kvRel) || !strings.Contains(out, secRel) {
		t.Errorf("próximos passos: %s", out)
	}

	// Template intocado: encrypt recusa e nada muda.
	before := read(t, dir, kvRel)
	if _, err := run(t, "encrypt", "--credito", kvRel); err == nil || !strings.Contains(err.Error(), "troque o exemplo") {
		t.Errorf("deveria recusar o exemplo: %v", err)
	}
	if read(t, dir, kvRel) != before {
		t.Error("JSON do KV não pode mudar quando o encrypt falha")
	}

	// Preenche e criptografa.
	sec := strings.Replace(read(t, dir, secRel), `"NOME-DA-VARIAVEL": "valor real"`, `"DB-PASSWORD": "s3nh4", "API-KEY": "k3y"`, 1)
	if err := os.WriteFile(filepath.Join(dir, secRel), []byte(sec), 0o600); err != nil {
		t.Fatal(err)
	}
	// Chave de outra superintendência: recusado.
	if _, err := run(t, "encrypt", "--financeiro", kvRel); err == nil {
		t.Error("chave de outra superintendência deveria ser recusada")
	}
	// sops falhando: JSON restaurado e .secrets.json mantido.
	fake.fail = true
	if _, err := run(t, "encrypt", "--credito", kvRel); err == nil || !strings.Contains(err.Error(), "voltou ao conteúdo anterior") {
		t.Errorf("esperava restauração: %v", err)
	}
	fake.fail = false
	if read(t, dir, kvRel) != before {
		t.Error("JSON deveria ter sido restaurado")
	}
	// Agora vai (aceita também o caminho do .secrets.json).
	out, err = run(t, "encrypt", "--credito", secRel)
	if err != nil {
		t.Fatal(err, out)
	}
	kv := read(t, dir, kvRel)
	if !strings.Contains(kv, `"ENC[s3nh4]"`) || !strings.Contains(kv, `"name": "credito"`) {
		t.Errorf("KV criptografado:\n%s", kv)
	}
	if _, err := os.Stat(filepath.Join(dir, secRel)); !os.IsNotExist(err) {
		t.Error(".secrets.json deveria ter sido apagado")
	}
	if out, err := run(t, "validate"); err != nil {
		t.Errorf("validate: %v %s", err, out)
	}

	// falco secrets recria o arquivo com os valores atuais; encrypt de novo troca o conjunto.
	if out, err := run(t, "secrets", "--credito", kvRel); err != nil {
		t.Fatal(err, out)
	}
	sec = read(t, dir, secRel)
	if !strings.Contains(sec, `"DB-PASSWORD": "s3nh4"`) || !strings.Contains(sec, "_leia-me") {
		t.Errorf("secrets recriado:\n%s", sec)
	}
	sec = strings.Replace(sec, `"API-KEY": "k3y",`, ``, 1)
	sec = strings.Replace(sec, `"API-KEY": "k3y"`, ``, 1)
	sec = strings.Replace(sec, `"DB-PASSWORD": "s3nh4"`, `"DB-PASSWORD": "nova"`, 1)
	if err := os.WriteFile(filepath.Join(dir, secRel), []byte(sec), 0o600); err != nil {
		t.Fatal(err)
	}
	if out, err := run(t, "encrypt", "--credito", kvRel); err != nil {
		t.Fatal(err, out, sec)
	}
	kv = read(t, dir, kvRel)
	if !strings.Contains(kv, `"ENC[nova]"`) || strings.Contains(kv, "API-KEY") {
		t.Errorf("o arquivo é o conjunto completo:\n%s", kv)
	}
	// Já criptografado e sem .secrets.json: orienta a usar falco secrets.
	if _, err := run(t, "encrypt", "--credito", kvRel); err == nil || !strings.Contains(err.Error(), "falco secrets") {
		t.Errorf("esperava orientar falco secrets: %v", err)
	}
}

func TestNewRegionAndValidation(t *testing.T) {
	dir := repoTemp(t, "credito")
	if out, err := run(t, "new", "keyvault", "--solution", "pix", "--env", "prd"); err != nil {
		t.Fatal(err, out)
	}
	if !strings.Contains(read(t, dir, "pix/prd/keyvault/kv-credito-pix-prd.json"), `"location": "brazilsouth"`) {
		t.Error("prd deve usar brazilsouth por padrão")
	}
	if out, err := run(t, "new", "keyvault", "--solution", "pix", "--env", "hml", "--region", "westus3", "--name", "kv-credito-pix-w3"); err != nil {
		t.Fatal(err, out)
	}
	if !strings.Contains(read(t, dir, "pix/hml/keyvault/kv-credito-pix-w3.json"), `"location": "westus3"`) {
		t.Error("--region")
	}
	if out, err := run(t, "validate"); err != nil || !strings.Contains(out, "⚠") {
		t.Errorf("validate deve passar avisando dos .secrets.json pendentes: %v %s", err, out)
	}
	cases := [][]string{
		{"new", "keyvault", "--solution", "Pix", "--env", "hml"},
		{"new", "keyvault", "--solution", "pix", "--env", "dev"},
		{"new", "keyvault", "--solution", "pix", "--env", "hml", "--region", "japaneast"},
		{"new", "keyvault", "--solution", "pix", "--env", "hml", "--name", "kv-outro", "--set", "secrets=DB_PASSWORD"},
		{"new", "naoexiste", "--solution", "pix", "--env", "hml"},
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

func TestInitCopiaMascoteEWorkflow(t *testing.T) {
	dir := repoTemp(t, "credito")
	out, err := run(t, "init", "credito", "--falco-version", "v9.9.9")
	if err != nil {
		t.Fatal(err, out)
	}
	png, err := os.ReadFile(filepath.Join(dir, ".github", "falco.png"))
	if err != nil {
		t.Fatal("falco init deve copiar o mascote:", err)
	}
	if !bytes.HasPrefix(png, []byte("\x89PNG")) {
		t.Error(".github/falco.png não é um PNG (foi tratado como template?)")
	}
	wf := read(t, dir, ".github/workflows/falco.yml")
	for _, want := range []string{"issue_comment:", "contents: write", "actions: read", "falco.yml@v9.9.9"} {
		if !strings.Contains(wf, want) {
			t.Errorf("workflow sem %q:\n%s", want, wf)
		}
	}
}

func TestFluxoRoleAssignment(t *testing.T) {
	dir := repoTemp(t, "credito")
	// Identidade + NSG + role no NSG para a identidade.
	if out, err := run(t, "new", "managedidentity", "--solution", "pix", "--env", "hml"); err != nil {
		t.Fatal(err, out)
	}
	if out, err := run(t, "new", "nsg", "--solution", "pix", "--env", "hml"); err != nil {
		t.Fatal(err, out)
	}
	if !strings.Contains(read(t, dir, "pix/hml/nsg/nsg-pix-hml.json"), `"rules": []`) {
		t.Error("nsg deve nascer com rules vazio para o dev editar")
	}
	out, err := run(t, "new", "roleassignment", "--solution", "pix", "--env", "hml", "--name", "ra-app-nsg",
		"--set", "target_type=nsg", "--set", "target_name=nsg-pix-hml", "--set", "role=Reader",
		"--set", "managed_identity=id-pix-hml")
	if err != nil {
		t.Fatal(err, out)
	}
	ra := read(t, dir, "pix/hml/roleassignment/ra-app-nsg.json")
	for _, want := range []string{`"location": "brazilsouth"`, `"principal_type": "managedidentity"`, `"managed_identity": "id-pix-hml"`} {
		if !strings.Contains(ra, want) {
			t.Errorf("falta %s:\n%s", want, ra)
		}
	}
	if out, err := run(t, "validate"); err != nil {
		t.Errorf("validate: %v %s", err, out)
	}

	cases := map[string][]string{
		"role fora da lista": {"--name", "ra-1", "--set", "role=Owner", "--set", "principal_type=object_id",
			"--set", "principal_id=11111111-2222-3333-4444-555555555555"},
		"role não permitida no escopo": {"--name", "ra-2", "--set", "target_type=nsg", "--set", "target_name=nsg-pix-hml",
			"--set", "role=AcrPull", "--set", "managed_identity=id-pix-hml"},
		"alvo inexistente": {"--name", "ra-3", "--set", "target_type=nsg", "--set", "target_name=nao-existe",
			"--set", "role=Reader", "--set", "managed_identity=id-pix-hml"},
		"identidade inexistente": {"--name", "ra-4", "--set", "role=Reader", "--set", "managed_identity=id-x"},
	}
	for name, extra := range cases {
		args := append([]string{"new", "roleassignment", "--solution", "pix", "--env", "hml"}, extra...)
		if out, err := run(t, args...); err == nil {
			t.Errorf("%s: deveria falhar: %s", name, out)
		}
	}

	// principal_type=object_id descarta o managed_identity do padrão (x-falco-when).
	if out, err := run(t, "new", "roleassignment", "--solution", "pix", "--env", "hml", "--name", "ra-obj",
		"--set", "role=Storage Blob Data Reader", "--set", "principal_type=object_id",
		"--set", "principal_id=11111111-2222-3333-4444-555555555555"); err != nil {
		t.Fatal(err, out)
	}
	if obj := read(t, dir, "pix/hml/roleassignment/ra-obj.json"); strings.Contains(obj, "managed_identity") {
		t.Errorf("managed_identity não vale com object_id:\n%s", obj)
	}
	if out, err := run(t, "validate"); err != nil {
		t.Errorf("validate: %v %s", err, out)
	}
}

func TestFluxoFase2(t *testing.T) {
	dir := repoTemp(t, "credito")
	// Standard: sem private endpoint, não precisa de subnet; campos só do Premium não são gravados.
	if out, err := run(t, "new", "servicebus", "--solution", "pix", "--env", "hml", "--set", "queues=pedidos,pagamentos"); err != nil {
		t.Fatal(err, out)
	}
	sb := read(t, dir, "pix/hml/servicebus/sb-credito-pix-hml.json")
	if strings.Contains(sb, "capacity") || strings.Contains(sb, "private_endpoint_subnet") || !strings.Contains(sb, `"pagamentos"`) {
		t.Errorf("servicebus Standard:\n%s", sb)
	}
	if out, err := run(t, "new", "containerregistry", "--solution", "pix", "--env", "hml"); err != nil {
		t.Fatal(err, out)
	}
	if !strings.Contains(read(t, dir, "pix/hml/containerregistry/acrcreditopixhml.json"), `"sku": "Standard"`) {
		t.Error("ACR padrão Standard")
	}
	if out, err := run(t, "validate"); err != nil {
		t.Errorf("validate: %v %s", err, out)
	}
	// Subnet fora do catálogo é recusada antes de gravar.
	if out, err := run(t, "new", "storage", "--solution", "pix", "--env", "hml", "--set", "private_endpoint_subnet=nao-existe"); err == nil ||
		!strings.Contains(err.Error(), "catálogo") {
		t.Errorf("subnet inexistente deveria falhar: %v %s", err, out)
	}
	// Role de storage no storage: permitida; de Service Bus no storage: não.
	if out, err := run(t, "new", "roleassignment", "--solution", "pix", "--env", "hml", "--name", "ra-sb",
		"--set", "target_type=servicebus", "--set", "target_name=sb-credito-pix-hml",
		"--set", "role=Azure Service Bus Data Sender", "--set", "principal_type=object_id",
		"--set", "principal_id=11111111-2222-3333-4444-555555555555"); err != nil {
		t.Fatal(err, out)
	}
	if out, err := run(t, "new", "roleassignment", "--solution", "pix", "--env", "hml", "--name", "ra-x",
		"--set", "target_type=containerregistry", "--set", "target_name=acrcreditopixhml",
		"--set", "role=Azure Service Bus Data Sender", "--set", "principal_type=object_id",
		"--set", "principal_id=11111111-2222-3333-4444-555555555555"); err == nil {
		t.Errorf("role de Service Bus no ACR deveria falhar: %s", out)
	}
}

func TestFluxoFase3(t *testing.T) {
	dir := repoTemp(t, "credito")
	if out, err := run(t, "new", "appserviceplan", "--solution", "pix", "--env", "hml"); err != nil {
		t.Fatal(err, out)
	}
	// Web app: subnet do catálogo (rede de teste), domínio padrão do ambiente, plano na mesma região.
	out, err := run(t, "new", "webapp", "--solution", "pix", "--env", "hml",
		"--set", "app_service_plan=asp-pix-hml", "--set", "subnet=falco-teste-appservice",
		"--set", "hostname_prefix=pix-api", "--set", "runtime=node", "--set", "runtime_version=22-lts")
	if err != nil {
		t.Fatal(err, out)
	}
	app := read(t, dir, "pix/hml/webapp/app-credito-pix-hml.json")
	for _, want := range []string{`"domain": "hml.empresa.com.br"`, `"subnet": "falco-teste-appservice"`, `"always_on": true`} {
		if !strings.Contains(app, want) {
			t.Errorf("falta %s:\n%s", want, app)
		}
	}
	if strings.Contains(app, "docker_image") {
		t.Errorf("docker_image só vale com runtime docker:\n%s", app)
	}
	if out, err := run(t, "validate"); err != nil {
		t.Errorf("validate: %v %s", err, out)
	}
	cases := map[string][]string{
		"plano em outra região": {"--name", "app-x", "--region", "brazilsouth", "--set", "app_service_plan=asp-pix-hml",
			"--set", "subnet=falco-teste-appservice", "--set", "hostname_prefix=x", "--set", "runtime=node", "--set", "runtime_version=22-lts"},
		"subnet de outro propósito": {"--name", "app-y", "--set", "app_service_plan=asp-pix-hml",
			"--set", "subnet=falco-teste-vm", "--set", "hostname_prefix=y", "--set", "runtime=node", "--set", "runtime_version=22-lts"},
		"domínio de prd em hml": {"--name", "app-z", "--set", "app_service_plan=asp-pix-hml", "--set", "domain=empresa.com.br",
			"--set", "subnet=falco-teste-appservice", "--set", "hostname_prefix=z", "--set", "runtime=node", "--set", "runtime_version=22-lts"},
		"plano inexistente": {"--name", "app-w", "--set", "app_service_plan=asp-x",
			"--set", "subnet=falco-teste-appservice", "--set", "hostname_prefix=w", "--set", "runtime=node", "--set", "runtime_version=22-lts"},
	}
	for name, extra := range cases {
		args := append([]string{"new", "webapp", "--solution", "pix", "--env", "hml"}, extra...)
		if out, err := run(t, args...); err == nil {
			t.Errorf("%s: deveria falhar: %s", name, out)
		}
	}
	// Docker: runtime_version some (x-falco-when) e docker_image vale.
	if out, err := run(t, "new", "webapp", "--solution", "pix", "--env", "hml", "--name", "app-docker",
		"--set", "app_service_plan=asp-pix-hml", "--set", "subnet=falco-teste-appservice", "--set", "hostname_prefix=pix-docker",
		"--set", "runtime=docker", "--set", "docker_image=acrcreditopixhml.azurecr.io/pix/api:1.0.0"); err != nil {
		t.Fatal(err, out)
	}
	if out, err := run(t, "new", "functionapp", "--solution", "pix", "--env", "hml",
		"--set", "app_service_plan=asp-pix-hml", "--set", "subnet=falco-teste-appservice",
		"--set", "runtime=python", "--set", "runtime_version=3.12"); err != nil {
		t.Fatal(err, out)
	}
	if !strings.Contains(read(t, dir, "pix/hml/functionapp/func-credito-pix-hml.json"), `"storage_account_name": "stfnpixhml"`) {
		t.Error("storage do host deve ter sugestão alfanumérica")
	}
	if out, err := run(t, "validate"); err != nil {
		t.Errorf("validate: %v %s", err, out)
	}
}

func TestFluxoFase4(t *testing.T) {
	dir := repoTemp(t, "credito")
	const sshKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIv2g/yP2ZIwOjWAWXzggFVcz6nD1jo3u+rM0/ABDyvw teste"
	if out, err := run(t, "new", "keyvault", "--solution", "pix", "--env", "hml"); err != nil {
		t.Fatal(err, out)
	}
	// Banco: Key Vault da senha + subnet delegada; storage_mb é enum numérico.
	if out, err := run(t, "new", "postgresql", "--solution", "pix", "--env", "hml",
		"--set", "subnet=falco-teste-postgresql", "--set", "password_keyvault=kv-credito-pix-hml",
		"--set", "storage_mb=65536", "--set", "databases=pix,auditoria"); err != nil {
		t.Fatal(err, out)
	}
	pg := read(t, dir, "pix/hml/postgresql/psql-credito-pix-hml.json")
	for _, want := range []string{`"storage_mb": 65536`, `"server_version": "16"`, `"password_version": 1`, `"administrator_login": "falcoadmin"`} {
		if !strings.Contains(pg, want) {
			t.Errorf("falta %s:\n%s", want, pg)
		}
	}
	if out, err := run(t, "new", "mysql", "--solution", "pix", "--env", "hml",
		"--set", "subnet=falco-teste-mysql", "--set", "password_keyvault=kv-credito-pix-hml"); err != nil {
		t.Fatal(err, out)
	}
	// VM: NSG na mesma região, chave SSH pública.
	if out, err := run(t, "new", "nsg", "--solution", "pix", "--env", "hml"); err != nil {
		t.Fatal(err, out)
	}
	if out, err := run(t, "new", "vm", "--solution", "pix", "--env", "hml",
		"--set", "subnet=falco-teste-vm", "--set", "nsg=nsg-pix-hml", "--set", "admin_ssh_public_key="+sshKey); err != nil {
		t.Fatal(err, out)
	}
	if out, err := run(t, "validate"); err != nil {
		t.Errorf("validate: %v %s", err, out)
	}

	cases := map[string][]string{
		"banco sem Key Vault": {"postgresql", "--name", "psql-a", "--set", "subnet=falco-teste-postgresql", "--set", "password_keyvault=kv-x"},
		"subnet de mysql no postgres": {"postgresql", "--name", "psql-b", "--set", "subnet=falco-teste-mysql",
			"--set", "password_keyvault=kv-credito-pix-hml"},
		"storage fora da lista": {"postgresql", "--name", "psql-c", "--set", "subnet=falco-teste-postgresql",
			"--set", "password_keyvault=kv-credito-pix-hml", "--set", "storage_mb=1000"},
		"NSG em outra região": {"vm", "--name", "vm-br", "--region", "brazilsouth", "--set", "subnet=falco-teste-vm",
			"--set", "nsg=nsg-pix-hml", "--set", "admin_ssh_public_key=" + sshKey},
		"chave privada no lugar da pública": {"vm", "--name", "vm-x", "--set", "subnet=falco-teste-vm",
			"--set", "admin_ssh_public_key=-----BEGIN OPENSSH PRIVATE KEY-----"},
	}
	for name, c := range cases {
		args := append([]string{"new", c[0], "--solution", "pix", "--env", "hml"}, c[1:]...)
		if out, err := run(t, args...); err == nil {
			t.Errorf("%s: deveria falhar: %s", name, out)
		}
	}

	// Regras do schema que o validate pega (JSON editado à mão): HA em burstable e login reservado.
	pgPath := filepath.Join(dir, "pix/hml/postgresql/psql-credito-pix-hml.json")
	orig := read(t, dir, "pix/hml/postgresql/psql-credito-pix-hml.json")
	for name, bad := range map[string]string{
		"HA em burstable": strings.Replace(orig, `"high_availability": false`, `"high_availability": true`, 1),
		"login reservado": strings.Replace(orig, `"administrator_login": "falcoadmin"`, `"administrator_login": "postgres"`, 1),
	} {
		if err := os.WriteFile(pgPath, []byte(bad), 0o600); err != nil {
			t.Fatal(err)
		}
		if out, err := run(t, "validate"); err == nil {
			t.Errorf("%s: validate deveria falhar: %s", name, out)
		}
	}
}
