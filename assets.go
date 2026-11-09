// Package falco expõe os arquivos do repositório que a CLI embute no binário.
// A versão do binário é a tag do Falco: os schemas e as superintendências embutidos são os daquela versão.
package falco

import "embed"

// Schemas são os JSON Schemas dos tipos de recurso (schemas/<tipo>.schema.json).
//
//go:embed schemas/*.schema.json
var Schemas embed.FS

// Superintendencias são os configs de onboarding (config/superintendencias/<sup>.json).
//
//go:embed all:config/superintendencias
var Superintendencias embed.FS

// Templates do repositório de uma superintendência (falco init).
//
//go:embed all:templates/superintendencia
var Templates embed.FS
