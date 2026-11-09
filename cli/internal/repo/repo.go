// Package repo descobre informações do repositório local da superintendência.
package repo

import (
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
)

// Root devolve a raiz do repositório git que contém dir.
func Root(dir string) (string, error) {
	out, err := exec.Command("git", "-C", dir, "rev-parse", "--show-toplevel").Output()
	if err != nil {
		return "", errors.New("não estou dentro de um repositório git (rode no clone do repositório da superintendência)")
	}
	return strings.TrimSpace(string(out)), nil
}

var remoteRE = regexp.MustCompile(`[:/]([^/:]+)/([^/]+?)(\.git)?/?$`)

// RepoFromRemote extrai owner e nome de uma URL de remote do GitHub (https ou ssh).
func RepoFromRemote(url string) (owner, name string, ok bool) {
	m := remoteRE.FindStringSubmatch(strings.TrimSpace(url))
	if m == nil {
		return "", "", false
	}
	return m[1], m[2], true
}

// Superintendencia descobre a superintendência pelo remote "origin" (o nome do repo É a superintendência).
// Sem remote, usa o nome da pasta.
func Superintendencia(root string) string {
	out, err := exec.Command("git", "-C", root, "remote", "get-url", "origin").Output()
	if err == nil {
		if _, name, ok := RepoFromRemote(string(out)); ok {
			return name
		}
	}
	return filepath.Base(root)
}

var solutionDir = regexp.MustCompile(`^[a-z][a-z0-9-]*$`)

// Solutions lista as solutions existentes (pastas da raiz com nome válido, fora das ocultas).
func Solutions(root string) ([]string, error) {
	entries, err := os.ReadDir(root)
	if err != nil {
		return nil, err
	}
	var out []string
	for _, e := range entries {
		if e.IsDir() && solutionDir.MatchString(e.Name()) {
			out = append(out, e.Name())
		}
	}
	sort.Strings(out)
	return out, nil
}

var workflowRef = regexp.MustCompile(`/falco/\.github/workflows/falco\.yml@(\S+)`)

// WorkflowVersion devolve a versão do Falco referenciada no .github/workflows/falco.yml do repo ("" se não achar).
func WorkflowVersion(root string) string {
	raw, err := os.ReadFile(filepath.Join(root, ".github", "workflows", "falco.yml"))
	if err != nil {
		return ""
	}
	if m := workflowRef.FindSubmatch(raw); m != nil {
		return string(m[1])
	}
	return ""
}

// Exists diz se o arquivo (relativo à raiz) existe.
func Exists(root, rel string) bool {
	_, err := os.Stat(filepath.Join(root, rel))
	return err == nil
}
