package resource

import (
	"fmt"
	"os"
	"path/filepath"

	"github.com/RodrigoPretes/falco/cli/internal/catalog"
	"github.com/RodrigoPretes/falco/cli/internal/secretsfile"
)

// Request é o que o dev pediu (pelo modo interativo ou pelas flags).
type Request struct {
	Ctx          Context
	SupDisplay   string // nome de exibição da superintendência (texto do arquivo de segredos)
	Type         catalog.ResourceType
	SolutionType catalog.ResourceType // schema do tipo "solution" (para criar a solution que ainda não existe)
	Name         string
	Values       map[string]any
}

// Tipos de FileOut.
const (
	KindSolution = "solution"
	KindSecrets  = "secrets" // <recurso>.secrets.json (texto puro, fora do Git)
)

// FileOut é um arquivo a gravar.
type FileOut struct {
	Path    string // relativo à raiz do repositório
	Content []byte
	Kind    string // "solution", "secrets" ou o tipo do recurso
}

// Plan calcula os arquivos a criar:
//   - o JSON da solution no ambiente, se ainda não existir (região do RG = default do schema da solution, Brasil);
//   - o JSON do recurso (região = a escolhida);
//   - o <recurso>.secrets.json, se o tipo tiver segredos (x-falco-kind: secrets). Os segredos NÃO vão para o JSON do
//     recurso aqui: o dev escreve no arquivo e o `falco encrypt` injeta criptografado.
//
// Não sobrescreve arquivo existente.
func Plan(root string, req Request) ([]FileOut, error) {
	var out []FileOut
	solPath := SolutionFilePath(req.Ctx)
	solExists := fileExists(filepath.Join(root, solPath))

	if req.Type.Name == KindSolution {
		if solExists {
			return nil, fmt.Errorf("%s já existe (para alterar, edite o arquivo e abra um PR)", solPath)
		}
		content, err := Encode(Build(req.Type, req.Ctx, "", Defaults(req.Type)))
		if err != nil {
			return nil, err
		}
		return []FileOut{{solPath, content, KindSolution}}, nil
	}

	if !solExists {
		content, err := Encode(Build(req.SolutionType, req.Ctx, "", Defaults(req.SolutionType)))
		if err != nil {
			return nil, err
		}
		out = append(out, FileOut{solPath, content, KindSolution})
	}

	resPath := FilePath(req.Ctx, req.Type.Name, req.Name)
	if fileExists(filepath.Join(root, resPath)) {
		return nil, fmt.Errorf("%s já existe (para alterar: edite o arquivo ou use falco secrets, e abra um PR)", resPath)
	}

	values := map[string]any{}
	for k, v := range req.Values {
		values[k] = v
	}
	var secretsOut *FileOut
	if f, ok := req.Type.SecretsField(); ok {
		seed, _ := values[f.Name].(map[string]string)
		delete(values, f.Name)
		secPath := secretsfile.PathFor(resPath)
		if fileExists(filepath.Join(root, secPath)) {
			return nil, fmt.Errorf("%s já existe", secPath)
		}
		content, err := secretsfile.Render(secretsfile.Info{
			ResourceName:     req.Name,
			ResourcePath:     resPath,
			Superintendencia: req.Ctx.Superintendencia,
			DisplayName:      req.SupDisplay,
			Environment:      req.Ctx.Environment,
		}, seed)
		if err != nil {
			return nil, err
		}
		secretsOut = &FileOut{secPath, content, KindSecrets}
	}

	content, err := Encode(Build(req.Type, req.Ctx, req.Name, values))
	if err != nil {
		return nil, err
	}
	out = append(out, FileOut{resPath, content, req.Type.Name})
	if secretsOut != nil {
		out = append(out, *secretsOut)
	}
	return out, nil
}

// WriteFiles grava os arquivos (cria as pastas). Permissão só do dono: o .secrets.json tem texto puro.
func WriteFiles(root string, files []FileOut) error {
	for _, f := range files {
		full := filepath.Join(root, filepath.FromSlash(f.Path))
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			return err
		}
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
