// Package sops chama o binário do sops com a chave da superintendência.
package sops

import (
	"bytes"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"strings"
)

// EncryptedRegex: só os valores de "secrets" são criptografados; o resto do JSON fica legível no PR.
const EncryptedRegex = "^secrets$"

// EncryptArgs monta os argumentos do `sops encrypt` para criptografar o arquivo no lugar com a chave informada.
// A chave vai explícita (--azure-kv) para não depender do .sops.yaml: é a superintendência escolhida no comando.
func EncryptArgs(keyURL, file string) []string {
	return []string{
		"encrypt", "--in-place",
		"--azure-kv", keyURL,
		"--encrypted-regex", EncryptedRegex,
		"--input-type", "json", "--output-type", "json",
		file,
	}
}

// EditArgs monta os argumentos do `sops edit` (a chave vem dos metadados do próprio arquivo).
func EditArgs(file string) []string {
	return []string{"edit", "--input-type", "json", "--output-type", "json", file}
}

// DecryptArgs monta os argumentos do `sops decrypt` (saída no stdout).
func DecryptArgs(file string) []string {
	return []string{"decrypt", "--input-type", "json", "--output-type", "json", file}
}

// Runner executa o sops. A CLI usa o binário; os testes usam um falso.
type Runner interface {
	Encrypt(dir, keyURL, file string) error
	Decrypt(dir, file string) ([]byte, error)
	Edit(dir, file string) error
}

// CLI é o Runner que chama o binário `sops` do PATH.
type CLI struct{}

func bin() (string, error) {
	b, err := exec.LookPath("sops")
	if err != nil {
		return "", errors.New("sops não encontrado no PATH (instale: https://github.com/getsops/sops/releases)")
	}
	return b, nil
}

const hint = "fez `az login`? está no grupo grp-falco-<superintendencia>-devs?"

func run(dir string, args []string, stdout *bytes.Buffer) error {
	b, err := bin()
	if err != nil {
		return err
	}
	cmd := exec.Command(b, args...)
	cmd.Dir = dir
	cmd.Stdin, cmd.Stdout, cmd.Stderr = os.Stdin, os.Stdout, os.Stderr
	var stderr bytes.Buffer
	if stdout != nil {
		cmd.Stdout = stdout
		cmd.Stderr = &stderr
	}
	if err := cmd.Run(); err != nil {
		msg := strings.TrimSpace(stderr.String())
		if msg != "" {
			return fmt.Errorf("sops falhou (%s): %s", hint, msg)
		}
		return fmt.Errorf("sops falhou (%s): %w", hint, err)
	}
	return nil
}

// Encrypt criptografa o arquivo no lugar.
func (CLI) Encrypt(dir, keyURL, file string) error { return run(dir, EncryptArgs(keyURL, file), nil) }

// Edit abre o `sops edit` ligado ao terminal.
func (CLI) Edit(dir, file string) error { return run(dir, EditArgs(file), nil) }

// Decrypt devolve o JSON descriptografado (não grava em disco).
func (CLI) Decrypt(dir, file string) ([]byte, error) {
	var out bytes.Buffer
	if err := run(dir, DecryptArgs(file), &out); err != nil {
		return nil, err
	}
	return out.Bytes(), nil
}
