// Comando falco: CLI das superintendências no Falco (ver cli/README.md).
package main

import (
	"fmt"
	"os"

	"github.com/RodrigoPretes/falco/cli/internal/commands"
)

func main() {
	root, err := commands.NewRoot()
	if err != nil {
		fmt.Fprintln(os.Stderr, "erro interno:", err)
		os.Exit(2)
	}
	if err := root.Execute(); err != nil {
		if commands.IsCancelled(err) {
			fmt.Fprintln(os.Stderr, "Cancelado.")
			os.Exit(130)
		}
		fmt.Fprintln(os.Stderr, "erro:", err)
		os.Exit(1)
	}
}
