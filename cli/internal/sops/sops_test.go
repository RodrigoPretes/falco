package sops

import (
	"strings"
	"testing"
)

func TestEncryptArgs(t *testing.T) {
	got := strings.Join(EncryptArgs("https://kv/keys/credito/1", "a/hml/keyvault/k.json"), " ")
	want := "encrypt --in-place --azure-kv https://kv/keys/credito/1 --encrypted-regex ^secrets$ --input-type json --output-type json a/hml/keyvault/k.json"
	if got != want {
		t.Errorf("\n%s\n%s", got, want)
	}
}
