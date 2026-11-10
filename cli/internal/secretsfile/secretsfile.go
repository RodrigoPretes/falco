// Package secretsfile cuida do <recurso>.secrets.json: o arquivo em texto puro onde o dev escreve as variáveis de
// ambiente ("NOME": "valor real"). Ele nunca vai para o Git (.gitignore); o `falco encrypt` lê, injeta os valores
// criptografados no JSON do recurso e apaga o arquivo.
package secretsfile

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"regexp"
	"sort"
	"strings"
)

// Suffix é o sufixo do arquivo de segredos.
const Suffix = ".secrets.json"

// Exemplo gravado no template. O encrypt recusa enquanto ele estiver lá.
const (
	ExampleName  = "NOME-DA-VARIAVEL"
	ExampleValue = "valor real"
)

// PathFor devolve o caminho do arquivo de segredos de um JSON de recurso (x.json -> x.secrets.json).
func PathFor(resourcePath string) string {
	return strings.TrimSuffix(resourcePath, ".json") + Suffix
}

// ResourceFor devolve o JSON do recurso de um arquivo de segredos (x.secrets.json -> x.json).
func ResourceFor(secretsPath string) string {
	return strings.TrimSuffix(secretsPath, Suffix) + ".json"
}

// IsSecretsFile diz se o caminho é um arquivo de segredos.
func IsSecretsFile(p string) bool { return strings.HasSuffix(p, Suffix) }

// Info descreve o recurso para o texto de ajuda do template.
type Info struct {
	ResourceName     string // ex.: kv-credito-pix-hml
	ResourcePath     string // caminho do JSON do recurso, relativo à raiz
	Superintendencia string // credito
	DisplayName      string // Crédito
	Environment      string // hml
}

func readme(i Info) []string {
	return []string{
		fmt.Sprintf("Variáveis de ambiente de %s (superintendência %s, %s).", i.ResourceName, i.DisplayName, i.Environment),
		`Uma por linha: "NOME-DA-VARIAVEL": "valor real". Nome: letras, números e hífen (sem _ e sem espaço). Valor: texto.`,
		"Troque o exemplo abaixo pelas suas variáveis (pode adicionar quantas quiser, separadas por vírgula).",
		fmt.Sprintf("Depois de preencher: falco encrypt --%s %s", i.Superintendencia, i.ResourcePath),
		"O encrypt grava os valores CRIPTOGRAFADOS no JSON do recurso e APAGA este arquivo. Ele nunca vai para o Git.",
		"Este arquivo é a lista COMPLETA: variável que sair daqui é removida do cofre no próximo apply.",
		fmt.Sprintf("Para alterar depois: falco secrets --%s %s (recria este arquivo com os valores atuais).", i.Superintendencia, i.ResourcePath),
	}
}

// Render monta o conteúdo do arquivo: _leia-me + variáveis (ordenadas). Sem variáveis, grava o exemplo.
func Render(i Info, vars map[string]string) ([]byte, error) {
	if len(vars) == 0 {
		vars = map[string]string{ExampleName: ExampleValue}
	}
	names := make([]string, 0, len(vars))
	for k := range vars {
		names = append(names, k)
	}
	sort.Strings(names)

	var b bytes.Buffer
	b.WriteString("{\n  \"_leia-me\": [\n")
	lines := readme(i)
	for n, l := range lines {
		s, err := marshal(l)
		if err != nil {
			return nil, err
		}
		b.WriteString("    " + s)
		if n < len(lines)-1 {
			b.WriteString(",")
		}
		b.WriteString("\n")
	}
	b.WriteString("  ]")
	for _, k := range names {
		ks, err := marshal(k)
		if err != nil {
			return nil, err
		}
		vs, err := marshal(vars[k])
		if err != nil {
			return nil, err
		}
		b.WriteString(",\n  " + ks + ": " + vs)
	}
	b.WriteString("\n}\n")
	return b.Bytes(), nil
}

func marshal(s string) (string, error) {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(s); err != nil {
		return "", err
	}
	return strings.TrimRight(buf.String(), "\n"), nil
}

// Write grava o arquivo com permissão só do dono (contém segredos em texto puro).
func Write(path string, content []byte) error {
	return os.WriteFile(path, content, 0o600)
}

// Parse lê o conteúdo e valida: chaves que começam com "_" são comentários; nomes pelo keyPattern (do schema);
// recusa o exemplo, valores vazios e arquivo sem variáveis.
func Parse(raw []byte, keyPattern string) (map[string]string, error) {
	var doc map[string]any
	if err := json.Unmarshal(raw, &doc); err != nil {
		return nil, fmt.Errorf("JSON inválido (confira aspas e vírgulas): %w", err)
	}
	var re *regexp.Regexp
	if keyPattern != "" {
		re, _ = regexp.Compile(keyPattern)
	}
	out := map[string]string{}
	var problems []string
	for k, v := range doc {
		if strings.HasPrefix(k, "_") {
			continue
		}
		s, ok := v.(string)
		switch {
		case !ok:
			problems = append(problems, fmt.Sprintf("%s: o valor precisa ser texto entre aspas", k))
			continue
		case k == ExampleName:
			problems = append(problems, fmt.Sprintf("troque o exemplo %s pelas suas variáveis", ExampleName))
			continue
		case re != nil && !re.MatchString(k):
			problems = append(problems, fmt.Sprintf("%s: nome inválido (só letras, números e hífen; sem _ e sem espaço)", k))
			continue
		case strings.TrimSpace(s) == "" || s == ExampleValue:
			problems = append(problems, fmt.Sprintf("%s: preencha o valor real", k))
			continue
		}
		out[k] = s
	}
	sort.Strings(problems)
	if len(problems) > 0 {
		return nil, fmt.Errorf("%s", strings.Join(problems, "; "))
	}
	if len(out) == 0 {
		return nil, fmt.Errorf("nenhuma variável no arquivo")
	}
	return out, nil
}

// Read lê e valida o arquivo.
func Read(path, keyPattern string) (map[string]string, error) {
	raw, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	vars, err := Parse(raw, keyPattern)
	if err != nil {
		return nil, fmt.Errorf("%s: %w", path, err)
	}
	return vars, nil
}
