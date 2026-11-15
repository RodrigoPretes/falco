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

// Regions é a lista de regiões da CLI e os padrões por ambiente (config/regions.json).
//
//go:embed config/regions.json
var Regions []byte

// Networks é o catálogo de subnets/zonas privadas existentes por ambiente (config/networks.json).
//
//go:embed config/networks.json
var Networks []byte

// Domains são os domínios wildcard por ambiente (config/domains.json).
//
//go:embed config/domains.json
var Domains []byte

// Roles é a allowlist de roles atribuíveis pelas superintendências (config/roles.json).
//
//go:embed config/roles.json
var Roles []byte

// Templates do repositório de uma superintendência (falco init).
//
//go:embed all:templates/superintendencia
var Templates embed.FS
