package repo

import "testing"

func TestRepoFromRemote(t *testing.T) {
	cases := map[string]string{
		"https://github.com/RodrigoPretes/credito.git\n": "credito",
		"git@github.com:RodrigoPretes/financeiro.git":    "financeiro",
		"https://github.com/RodrigoPretes/estrategia":    "estrategia",
	}
	for url, want := range cases {
		owner, name, ok := RepoFromRemote(url)
		if !ok || name != want || owner != "RodrigoPretes" {
			t.Errorf("%q -> %s/%s %v", url, owner, name, ok)
		}
	}
}
