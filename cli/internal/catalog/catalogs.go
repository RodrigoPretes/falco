package catalog

import (
	"encoding/json"
	"fmt"
	"sort"
)

// Subnet é uma subnet existente oferecida às superintendências (config/networks.json).
type Subnet struct {
	Key     string `json:"-"`
	ID      string `json:"id"`
	Region  string `json:"region"`
	Purpose string `json:"purpose"`
	Label   string `json:"label"`
}

// EnvNetwork é o catálogo de rede de um ambiente.
type EnvNetwork struct {
	Subnets         map[string]Subnet `json:"subnets"`
	PrivateDNSZones map[string]string `json:"private_dns_zones"`
}

// Networks é o config/networks.json.
type Networks struct {
	Environments map[string]EnvNetwork `json:"environments"`
}

// SubnetPurposes são os propósitos aceitos (x-falco-subnet-purpose).
var SubnetPurposes = []string{"appservice", "postgresql", "mysql", "privateendpoint", "vm"}

// LoadNetworks interpreta o config/networks.json e confere propósito e região de cada subnet.
func LoadNetworks(raw []byte, regions Regions) (Networks, error) {
	var n Networks
	if err := json.Unmarshal(raw, &n); err != nil {
		return n, fmt.Errorf("config/networks.json: %w", err)
	}
	for env, en := range n.Environments {
		for key, s := range en.Subnets {
			if !containsString(SubnetPurposes, s.Purpose) {
				return n, fmt.Errorf("config/networks.json: %s/%s: purpose %q inválido (%v)", env, key, s.Purpose, SubnetPurposes)
			}
			if !regions.Has(s.Region) {
				return n, fmt.Errorf("config/networks.json: %s/%s: região %q fora de config/regions.json", env, key, s.Region)
			}
			if s.ID == "" {
				return n, fmt.Errorf("config/networks.json: %s/%s: sem id", env, key)
			}
		}
	}
	return n, nil
}

// Subnet procura uma subnet do ambiente pela chave.
func (n Networks) Subnet(env, key string) (Subnet, bool) {
	s, ok := n.Environments[env].Subnets[key]
	s.Key = key
	return s, ok
}

// SubnetsFor lista (ordenado pela chave) as subnets do ambiente com o propósito e a região pedidos.
// region vazia = qualquer região.
func (n Networks) SubnetsFor(env, purpose, region string) []Subnet {
	var out []Subnet
	for key, s := range n.Environments[env].Subnets {
		if s.Purpose != purpose || (region != "" && s.Region != region) {
			continue
		}
		s.Key = key
		out = append(out, s)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Key < out[j].Key })
	return out
}

// Domains é o config/domains.json: domínios wildcard por ambiente (o primeiro é o padrão).
type Domains map[string][]string

// LoadDomains interpreta o config/domains.json (ignora chaves que começam com "_").
func LoadDomains(raw []byte) (Domains, error) {
	var all map[string]json.RawMessage
	if err := json.Unmarshal(raw, &all); err != nil {
		return nil, fmt.Errorf("config/domains.json: %w", err)
	}
	out := Domains{}
	for k, v := range all {
		if len(k) > 0 && k[0] == '_' {
			continue
		}
		var list []string
		if err := json.Unmarshal(v, &list); err != nil {
			return nil, fmt.Errorf("config/domains.json: %s: %w", k, err)
		}
		out[k] = list
	}
	return out, nil
}

// Has diz se o domínio é oferecido no ambiente.
func (d Domains) Has(env, domain string) bool {
	return containsString(d[env], domain)
}

// Role é uma role que as superintendências podem atribuir (config/roles.json).
type Role struct {
	Name    string   `json:"name"`
	ID      string   `json:"id"`
	Targets []string `json:"targets"`
}

// Roles é a allowlist de roles.
type Roles []Role

// ForbiddenRoles nunca podem estar na allowlist (dariam controle sobre permissões ou sobre o RG inteiro).
var ForbiddenRoles = []string{"Owner", "Contributor", "User Access Administrator", "Role Based Access Control Administrator"}

// LoadRoles interpreta o config/roles.json e recusa roles privilegiadas.
func LoadRoles(raw []byte) (Roles, error) {
	var doc struct {
		Roles Roles `json:"roles"`
	}
	if err := json.Unmarshal(raw, &doc); err != nil {
		return nil, fmt.Errorf("config/roles.json: %w", err)
	}
	seen := map[string]bool{}
	for _, r := range doc.Roles {
		if containsString(ForbiddenRoles, r.Name) {
			return nil, fmt.Errorf("config/roles.json: %s não pode ser atribuída pelas superintendências", r.Name)
		}
		if r.ID == "" || len(r.Targets) == 0 {
			return nil, fmt.Errorf("config/roles.json: %s sem id ou targets", r.Name)
		}
		if seen[r.Name] {
			return nil, fmt.Errorf("config/roles.json: %s repetida", r.Name)
		}
		seen[r.Name] = true
	}
	return doc.Roles, nil
}

// Find procura a role pelo nome.
func (rs Roles) Find(name string) (Role, bool) {
	for _, r := range rs {
		if r.Name == name {
			return r, true
		}
	}
	return Role{}, false
}

// Names devolve os nomes na ordem do arquivo.
func (rs Roles) Names() []string {
	var out []string
	for _, r := range rs {
		out = append(out, r.Name)
	}
	return out
}

func containsString(list []string, s string) bool {
	for _, x := range list {
		if x == s {
			return true
		}
	}
	return false
}
