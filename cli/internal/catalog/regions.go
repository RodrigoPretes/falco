package catalog

import (
	"encoding/json"
	"fmt"
)

// Region é uma região oferecida pela CLI.
type Region struct {
	Name  string `json:"name"`
	Label string `json:"label"`
}

// Regions é o config/regions.json: lista de regiões, padrão por ambiente e região fixa do resource group.
type Regions struct {
	ResourceGroup string            `json:"resource_group"`
	Defaults      map[string]string `json:"defaults"`
	List          []Region          `json:"regions"`
}

// LoadRegions interpreta o config/regions.json e confere a consistência (padrões e RG precisam estar na lista).
func LoadRegions(raw []byte) (Regions, error) {
	var r Regions
	if err := json.Unmarshal(raw, &r); err != nil {
		return r, fmt.Errorf("config/regions.json: %w", err)
	}
	if len(r.List) == 0 {
		return r, fmt.Errorf("config/regions.json: lista de regiões vazia")
	}
	if !r.Has(r.ResourceGroup) {
		return r, fmt.Errorf("config/regions.json: resource_group %q fora da lista", r.ResourceGroup)
	}
	for env, def := range r.Defaults {
		if !r.Has(def) {
			return r, fmt.Errorf("config/regions.json: padrão de %s (%q) fora da lista", env, def)
		}
	}
	return r, nil
}

// Has diz se a região está na lista.
func (r Regions) Has(name string) bool {
	for _, x := range r.List {
		if x.Name == name {
			return true
		}
	}
	return false
}

// Default devolve a região padrão do ambiente (ou a primeira da lista).
func (r Regions) Default(env string) string {
	if d, ok := r.Defaults[env]; ok {
		return d
	}
	return r.List[0].Name
}

// Names devolve os nomes na ordem da lista.
func (r Regions) Names() []string {
	out := make([]string, 0, len(r.List))
	for _, x := range r.List {
		out = append(out, x.Name)
	}
	return out
}
