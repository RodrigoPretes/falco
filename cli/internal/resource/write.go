package resource

import (
	"fmt"
	"os"
	"path/filepath"

	"github.com/RodrigoPretes/falco/cli/internal/catalog"
)

// Request é o que o dev pediu (pelo modo interativo ou pelas flags).
type Request struct {
	Ctx          Context
	Type         catalog.ResourceType
	SolutionType catalog.ResourceType // schema do tipo "solution" (para criar a solution que ainda não existe)
	Name         string
	Values       map[string]any
}

// FileOut é um arquivo a gravar.
type FileOut struct {
	Path    string // relativo à raiz do repositório
	Content []byte
	Kind    string // "solution" ou o tipo do recurso
}

// Plan calcula os arquivos a criar: o JSON da solution no ambiente (se ainda não existir) e o do recurso.
// Não sobrescreve arquivo existente.
func Plan(root string, req Request) ([]FileOut, error) {
	var out []FileOut
	solPath := SolutionFilePath(req.Ctx)
	solExists := fileExists(filepath.Join(root, solPath))

	if req.Type.Name == "solution" {
		if solExists {
			return nil, fmt.Errorf("%s já existe (para alterar, edite o arquivo e abra um PR)", solPath)
		}
		content, err := Encode(Build(req.Type, req.Ctx, "", req.Values))
		if err != nil {
			return nil, err
		}
		return []FileOut{{solPath, content, "solution"}}, nil
	}

	if !solExists {
		solValues := Defaults(req.SolutionType)
		// Mesma região do recurso, se o dev escolheu uma.
		if loc, ok := req.Values["location"]; ok {
			if _, has := req.SolutionType.Field("location"); has {
				solValues["location"] = loc
			}
		}
		content, err := Encode(Build(req.SolutionType, req.Ctx, "", solValues))
		if err != nil {
			return nil, err
		}
		out = append(out, FileOut{solPath, content, "solution"})
	}

	resPath := FilePath(req.Ctx, req.Type.Name, req.Name)
	if fileExists(filepath.Join(root, resPath)) {
		return nil, fmt.Errorf("%s já existe (para alterar: falco edit ou edite o arquivo, e abra um PR)", resPath)
	}
	content, err := Encode(Build(req.Type, req.Ctx, req.Name, req.Values))
	if err != nil {
		return nil, err
	}
	return append(out, FileOut{resPath, content, req.Type.Name}), nil
}

// WriteFiles grava os arquivos (cria as pastas).
func WriteFiles(root string, files []FileOut) error {
	for _, f := range files {
		full := filepath.Join(root, filepath.FromSlash(f.Path))
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			return err
		}
		// O arquivo pode receber segredos em texto puro até o `falco encrypt`: só o dono lê.
		if err := os.WriteFile(full, f.Content, 0o600); err != nil {
			return err
		}
	}
	return nil
}

func fileExists(p string) bool {
	_, err := os.Stat(p)
	return err == nil
}
