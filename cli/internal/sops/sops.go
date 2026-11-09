// Package sops chama o binário do sops com a chave da superintendência.
package sops

import (
	"errors"
	"fmt"
	"os"
	"os/exec"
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

// Run executa o sops no diretório dir, ligado ao terminal.
func Run(dir string, args []string) error {
	bin, err := exec.LookPath("sops")
	if err != nil {
		return errors.New("sops não encontrado no PATH (instale: https://github.com/getsops/sops/releases)")
	}
	cmd := exec.Command(bin, args...)
	cmd.Dir = dir
	cmd.Stdin, cmd.Stdout, cmd.Stderr = os.Stdin, os.Stdout, os.Stderr
	if err := cmd.Run(); err != nil {
		return fmt.Errorf("sops falhou (fez `az login`? está no grupo de devs da superintendência?): %w", err)
	}
	return nil
}
